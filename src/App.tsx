import { useCanvasGestures } from './useCanvasGestures';
import { unlabeledControl } from './editor-label';
import { useDelayed } from './useDelayed';
import { pageSelectionSide, pageSideAt, stepPageSelection } from './page-selection';
import { canSwapPages, editableSpread, keepSets, layoutMime, shownContentTargets } from './page-editor';
import { keptEdit } from './kept-edit';
import type { ContentTarget, KeptItem } from './page-editor';
import { boxBase, coverInstance, coverSheet, emptyCoverSheet, scopeSpread, sheetIn } from './project';
import { boxDeclaration, takePhotoOut } from './photo-sets';
import { leavesEditorAlone } from './agent-footprint';
import type { AgentFootprint } from './agent-footprint';
import { coverLayoutsFor, coverPlaceholderHeight, resolveCover } from './cover';
import { coverLayoutsOffered, storedCover, withDefaultCover } from './default-cover';
import { sheetTemplate } from './cover-sheet';
import { CoverGuides } from './CoverGuides';
import { coverGuides, spreadGuides } from './canvas-guides';
import type { PageSide } from './project';
import { layoutFootprint, shownLayoutStates } from './layouts';
import { CanvasHover } from './CanvasHover';
import { inspectorTargets } from './inspector-targets';
import type { InspectorTarget } from './inspector-targets';
import { useLiveCallback } from './useLiveCallback';
import { usePhotoView } from './PhotoViewMenu';
import { isPhotoViewCommand } from './photo-view';
import { bookPhotoProviders } from './source-properties';
import { captureViewAnchor, restoreViewAnchor } from './view-anchor';
import type { ViewAnchor } from './view-anchor';
import { assetUsage, fileExtensions } from './asset-usage';
import { applySourcePlan, dropSet, placementNotice, plannedCount, sourcePlan } from './source-placement';
import { importFeedback } from './import-feedback';
import { commandState } from './commands';
import { composingKey } from './editor-keys';
import { SpreadBar } from './SpreadBar';
import { canSwapPagesOf, insertionAfter, isSpreadCommand, spreadCommandState } from './spread-commands';
import type { ActiveBookEditor, BookMenuState, TaskProgress } from './desktop';
import { TaskStatus, taskProgress } from './TaskStatus';
import { bookName, bookTitle } from './book-name';
import { useFileDropMode } from './drop-mode';
import { openInLabel, optionDropMode, sourceEntries, sourceProvider } from './source-locations';
import type { ImportMode } from './source-locations';
import { showsInLightroom, showsInPhotos } from './asset-menu';
import { flushSync } from 'react-dom';
import { useCallback, useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState } from 'react';
import type { CSSProperties, DragEvent, KeyboardEvent } from 'react';
import { bookLayout, maxThumbnailIds, thumbnailCaptureSize, gridColumns, isRenderOrigin, photoPreviewUrl } from './desktop';
import { resolveTarget, targetAnchor, targetKey } from './edit-targets';
import type { TargetAnchor } from './edit-targets';
import type { BookGeometry, BookStatusEvent, CanvasLayout, Command, SpreadCommand, ImportRequest, Issue, PreviewProgress, ProjectChange, ProjectSummary, Rect, RenderStatus, SheetMetadata, SourceAction, TemplateInfo } from './desktop';
import { dividerSpace, editorMinimumSize, PanelButton, PanelDivider, panelCommand, panelSpace, useCanvasLayout, useCoverShown, usePanels, useSectionOpen } from './panels';
import { PanelSection } from './PanelSection';
import { Icon } from './Icon';
import { ActionMenu } from './ActionMenu';
import { ArtworkPreview } from './ArtworkPreview';
import { thumbnailInputs } from './thumbnail-preview';
import { useThumbnailArtwork, useTileMotion } from './useThumbnailArtwork';
import { useCanvasArtwork, useSheetMotion } from './useCanvasArtwork';
import { LiveSheetFrame } from './LiveSheetFrame';
import { measureStageSheets, mergeSheetMetadata, projectStageGeometry } from './canvas-geometry';
import type { RevisionedSheetMetadata, StageSheetRect } from './canvas-geometry';
import type { CropPreview, EmptiedBox } from './BookFrame';
import { AgentStatus } from './AgentStatus';
import { SyncStatus } from './SyncStatus';
import { SyncConflictHost } from './SyncConflictDialog';
import { revealIn } from './reveal';
import { EditPopover, markedNodes, MarkedFields } from './EditPopover';
import { CropEditor } from './CropEditor';
import type { CropSettingsRow } from './CropBar';
import { visibleControls } from './controls';
import { ElementEditorDialog } from './ElementEditor';
import type { HostSurface } from './runtime-exports';
import { documentEditorFor, editorTargetGone } from './editor-session';
import { anchoredTarget, clickWithin, editedPlace, elementRect, hiddenOccurrence, inlinePlacement, presentationFor } from './inline-editors';
import type { OpenEditor } from './inline-editors';
import { FamilyChoice, HeldPicker, LayoutFamilyPicker } from './LayoutFamilyPicker';
import { InlineTextEditor } from './InlineTextEditor';
import { unsupportedEdit } from './host-edits';
import type { EditOperation, EditOperations } from './desktop';
import { textEditorOwner, textFits } from './inline-text';
import { boxPhoto, PhotoContent, textSource } from './BoxContent';
import type { BoxOperation } from './BoxContent';
import { captionAddress, printedCaption } from './inline-caption';
import { captionEdit, declaresCaptionBoxes, printsCaption } from './CaptionField';
import { ProjectFilesContext } from './Fields';
import { centered, getCrop, orientationKey, orientationOf, orientedSize, orientedSource, placementIn, placementOf, setPlacement, turn, turnNotice } from './spread';
import type { Placement, Turn } from './spread';
import { continuedSpread, editorLayoutsAt, firstEditorLayouts, newEditorSpread, openingSpreadStates, readEdit, resolveEditPath } from './editing';
import { describeLayoutChange, dragContent, editorLayoutChoices, editorLayoutPreviews, editorLayoutTarget, drawsAxes, pickerFamily, stateLayout, swapContent, sheetLayoutLabel, swapPages, switchLayout } from './layouts';
import { ModelFields } from './Fields';
import { attachedEditPaths, ownerEditPaths, sheetOfField, writeField, writeFieldIn } from './inspector-model';
import { usePanelModel } from './panel-model';
import { Inspector } from './Inspector';
import type { Edit } from './Inspector';
import { BookCheckIndicator } from './BookCheck';
import { takeAway, withoutReported } from './away-originals';
import { foundText } from './export-errors';
import type { PictureStatus } from './BookFrame';
import type { BookCheck } from './BookCheck';
import { QuickLook, Sources } from './Sources';
import { keptMime, photosMime, photoMime, sourceList, sourceTitle, textMime } from './source-items';
import { filteredSourceList, filterShowing, fitStripFilters, noStripFilters, quickLookList } from './photo-filter';
import type { StripFilters } from './photo-filter';
import type { PhotoFilter } from './source-properties';
import type { SourceKind, SourceRef, SourcesTab } from './source-items';
import { pageNumbers, pageLabel, pageSequence, pagesText, resolveFormat, sheetPages } from './format';
import type { ResolvedFormat } from './format';
import type { ProjectFiles, SpreadState, Values } from './project';
import type { FieldNode } from './inspector-model';
import type { PageEvents } from './page-protocol';
import { useListSelection } from './list-selection';
import { insertionProblem, spreadOrder, spreadSelectionOrder } from './spread-order';
import { spreadMime, useSpreadReorder } from './useSpreadReorder';
import { useToolbarDrag } from './useToolbarDrag';
import { openMarkdown } from './markdown-open';
import { isTextField } from './text-focus';
import { BookTitle } from './BookTitle';
import { COVER_SPREAD_ID, EMBEDDED_EDITOR_GLOBAL, EMBEDDED_EDITOR_READY_EVENT, EmbeddedEditorError, embeddedSheetIds, embeddedSheetIndex, finishEmbeddedEdits } from './embedded-editor';
import type { CommittedRevision, EmbeddedEditor, EmbeddedEditorRequest, EmbeddedFinishRef, EmbeddedSpreadInfo, EmbeddedSpreadOptions } from './embedded-editor';

const noSurfaces: readonly HostSurface[] = [];
type Owner = { page?: PageSide; type: 'photo' | 'markdown' | 'element'; id: string };
// `hidden`: the box or element is declared but not on the page, so the editor opens at the spread's corner.
type Target = BookGeometry['targets'][number] & { hidden?: boolean };
// The drop target key of a photo set's target, beside the boxes' `spread:page:box`.
const setTargetKey = (rect: { spread: string; page?: PageSide; set: string }) => rect.spread + ':' + (rect.page ? rect.page + ':' : '') + 'set:' + rect.set;
type InlineContext = {
  project: ProjectFiles['project']; spread: SpreadState; template: TemplateInfo; target: Target;
};

function inlineValues({ project, spread, template, target }: InlineContext) {
  return JSON.stringify([spread.split, scopeSpread(spread, target.page)?.definition, target.edits.map((path) => {
    const field = resolveEditPath(template, scopeSpread(spread, target.page)?.definition ?? '', path, target.page, scopeSpread(spread, target.page));
    return [field, field && readEdit(project, spread, field)];
  }), target.caption !== undefined && scopeSpread(spread, target.page)?.boxes[target.caption]?.photo]);
}

const isGridColumns = (command: Command): command is `grid-columns-${typeof gridColumns[number]}` =>
  gridColumns.some((count) => command === `grid-columns-${count}`);

// The editor shell must survive a template whose format cannot be resolved; the render reports why.
// A focused form field or rich text, or any control inside an open dialog, may hold an edit that is not saved yet, so
// it blocks agent saves. Returns the name the agent is told to finish, or undefined when focus blocks nothing.
function focusedEditorLabel(node: Element | null): string | undefined {
  if (!(node instanceof HTMLElement)) return;
  const dialog = node.closest('dialog');
  if (dialog) {
    const labelledBy = dialog.getAttribute('aria-labelledby');
    const name = dialog.getAttribute('aria-label') || (labelledBy && document.getElementById(labelledBy)?.textContent?.trim())
      || dialog.querySelector('h1, h2, h3')?.textContent?.trim();
    return name ? name + ' dialog' : 'open dialog';
  }
  if (!node.matches('input, textarea, select, [contenteditable="true"]')) return;
  const labels = node instanceof HTMLInputElement || node instanceof HTMLTextAreaElement || node instanceof HTMLSelectElement ? node.labels : null;
  const named = node.getAttribute('aria-label') || labels?.[0]?.textContent?.trim();
  if (named) return named;
  // Without a label of its own, say what it is and where (27 Nov: "focused editor control" alone told the agent nothing).
  const kind = node.matches('select') ? 'menu' : node.matches('[contenteditable="true"]') ? 'text' : 'field';
  const placeholder = node.getAttribute('placeholder')?.trim();
  const area = node.parentElement?.closest('[aria-label], [role="region"][aria-labelledby]');
  const where = area?.getAttribute('aria-label') || (area && document.getElementById(area.getAttribute('aria-labelledby') ?? '')?.textContent?.trim());
  return unlabeledControl(kind, placeholder || undefined, where || undefined);
}

function formatOf(template?: TemplateInfo) {
  try {
    return template && resolveFormat(template.format);
  } catch {
    return undefined;
  }
}

function Guides({ spread, format }: { spread: string; format: ResolvedFormat }) {
  const { trim, bleed, safe, spreadWidth, height } = format;
  const pages = sheetPages(format);
  return <div data-canvas-spread={spread} className="guides" aria-hidden="true">
    <div className="trim-guide" style={{ left: pages[0].trimX / spreadWidth * 100 + '%', top: bleed.top / height * 100 + '%', width: trim.width * pages.length / spreadWidth * 100 + '%', height: trim.height / height * 100 + '%' }} />
    {pages.length > 1 && <div className="gutter-guide" style={{ left: '50%', top: 0, height: '100%' }} />}
    {pages.map(({ side, trimX, safeLeft, safeRight }) => <div className="safe-guide" key={side} style={{
      left: (trimX + safeLeft) / spreadWidth * 100 + '%',
      top: (bleed.top + safe.top) / height * 100 + '%',
      width: (trim.width - safeLeft - safeRight) / spreadWidth * 100 + '%',
      height: (trim.height - safe.top - safe.bottom) / height * 100 + '%',
    }} />)}
  </div>;
}

// An empty book asks for its first spread: the template's opening spreads, or one layout that can start a book.
function EmptyBook({ template, writable, start }: { template?: TemplateInfo; writable: boolean; start: (layout?: string) => void }) {
  const layouts = template ? firstEditorLayouts(template.spreads, template.format) : [];
  const opening = template?.openingSpreads ?? [];
  return <section className="empty-book" aria-labelledby="empty-book-title">
    <div className="empty-book-art" aria-hidden="true"><span /><span /></div>
    <h2 id="empty-book-title">This book has no spreads yet</h2>
    {/* While the book cannot be edited, such as during a reload, the choices stay in place, disabled, so the screen
        does not change and change back. */}
    {!template ? <p className="muted">Loading the template…</p> : <>
      {opening.length > 0 && <button className="primary" disabled={!writable} onClick={() => start()}>
        Add {opening.length === 1 ? 'the opening spread' : 'the ' + opening.length + ' opening spreads'}</button>}
      {layouts.length > 0 ? <div className="empty-book-layouts" role="group" aria-label="Layouts for the first spread">
        {layouts.map((id) => <button key={id} disabled={!writable} onClick={() => start(id)}>
          {template.spreads[id].label}</button>)}
      </div> : <p className="error-text">This template has no layout that can start a book.</p>}
    </>}
  </section>;
}

export function App() {
  const api = window.imageflow;
  // The panel surfaces this host lacks: none, but in the test run without template frames the frames of editors and
  // component pickers, which the panel replaces by their fallbacks (ADR 0016).
  // Read once: each call across the context bridge returns a new array, which would rebuild every memo that depends on it.
  const [hostWithout] = useState(() => api?.hostWithout() ?? noSurfaces);
  const embeddedMode = !!(window as unknown as { __imageflowHost?: { embedded?: boolean } }).__imageflowHost?.embedded;
  const [inspectorHost, setInspectorHost] = useState<HTMLElement | null>(null);
  const [resizing, setResizing] = useState(false);
  const { panels, bottomMaximum, toggle: togglePanelState, show: showPanelState, resize: resizePanelState,
    surface, focusMode, focus, set: setPanelMode, dragging: panelDragging, modes: panelModes } = usePanels(resizing, side => beforePanelChange(side));
  const leftPanel = surface('left'), rightPanel = surface('right'), bottomPanel = surface('bottom');
  const [savedSummary, setSummary] = useState<ProjectSummary>();
  // Thumbnail artwork waits for the first canvas to show. On a cold open it would otherwise make its own render and
  // picture work beside the canvas and hold the canvas back (#337); later revisions capture alongside it.
  const [thumbsReleased, setThumbsReleased] = useState(false);
  const title = savedSummary ? bookTitle(savedSummary.project.title, savedSummary.folder) : undefined;
  useEffect(() => { if (title) document.title = title; }, [title]);
  const photoView = usePhotoView(savedSummary?.viewKey ?? savedSummary?.folder);
  const [projectInstance, setProjectInstance] = useState(0);
  const current = useRef<ProjectSummary>(undefined);
  const [spreadId, setSpreadId] = useState('');
  const [selectedSide, setSelectedSide] = useState<PageSide>();
  useToolbarDrag();
  const [template, setTemplate] = useState<TemplateInfo>();
  // The book as the app shows it: when the template's format offers an exterior cover, the book always has one (in the
  // first cover layout, possibly empty). What is saved may lack it: opening a book writes nothing, and `edit` writes the
  // cover only once a change touches it (storedCover).
  // The completed book is the same object for as long as the saved one and the cover it completes to are: the template
  // arrives anew with every render report, and what follows the book (usage, the panels) must not recompute for that.
  const completedSummary = useRef<{ saved: ProjectSummary; value: ProjectSummary }>(undefined);
  const summary = useMemo(() => {
    if (!savedSummary || !template) return savedSummary;
    const project = withDefaultCover(savedSummary.project, template);
    if (project === savedSummary.project) return savedSummary;
    const kept = completedSummary.current;
    if (kept?.saved === savedSummary && JSON.stringify(kept.value.project.cover) === JSON.stringify(project.cover)) return kept.value;
    const value = { ...savedSummary, project };
    completedSummary.current = { saved: savedSummary, value };
    return value;
  }, [savedSummary, template]);
  // Whether the exterior cover, the book's first sheet when its format has one, is the selected sheet.
  const [coverPicked, setCoverPicked] = useState(false);
  const spreadIdRef = useRef(spreadId);
  const coverPickedRef = useRef(coverPicked);
  spreadIdRef.current = spreadId;
  coverPickedRef.current = coverPicked;
  // Embedded editor lifecycle (see src/embedded-editor.ts): explicit handles for every active editor's flush, and
  // waits that resolve when React's real editing state and live sheet satisfy a lifecycle operation.
  const finishRefs = useRef<{ element: EmbeddedFinishRef; inline: EmbeddedFinishRef; popover: EmbeddedFinishRef; crop: EmbeddedFinishRef }>({
    element: { current: null }, inline: { current: null }, popover: { current: null }, crop: { current: null },
  });
  // `told`: the host refused the edit and has said so.
  const queueFailures = useRef<{ message: string; told?: boolean }[]>([]);
  const lifecycleDisposed = useRef(false);
  const lifecycleWaiters = useRef<Array<{ check: () => boolean; resolve: () => void; reject: (error: Error) => void; timer: ReturnType<typeof setTimeout> }>>([]);
  const embeddedActionsRef = useRef<EmbeddedEditor | null>(null);
  // The one stable editor object registered on the window for a mount: it forwards to whichever actions object the
  // latest render holds, and `dispose()` recognizes it by identity.
  const embeddedGlobalRef = useRef<EmbeddedEditor | null>(null);
  const selectRef = useRef<(id: string, scroll?: boolean, side?: PageSide) => void>(() => {});
  const coverGeometryRef = useRef<boolean>(false);
  const [render, setRender] = useState<RenderStatus>();
  (window as unknown as { imageflowBookStatus?: RenderStatus }).imageflowBookStatus = render;
  const [reload, setReload] = useState<'loading' | 'rendering' | { error: string }>();
  const [reloadEpoch, setReloadEpoch] = useState(0);
  // What a reload the app started says it is doing (`ProjectChange.stage`), shown while the book loads again.
  const [reloadStage, setReloadStage] = useState<TaskProgress>();
  useEffect(() => { if (reload !== 'loading') setReloadStage(undefined); }, [reload]);
  // A reload for photos that changed in Lightroom or whose previews came, and the previews being fetched.
  const [photoReload, setPhotoReload] = useState(false);
  // A reload for texts, photos or files changed outside the app (ProjectChange.quiet): the controls stay as they are and
  // what the user does meanwhile waits for it (reloadSettled), so they do not grey out and back with every save.
  const [quietReload, setQuietReload] = useState(false);
  const quietReloading = useRef(false);
  const reloadWaiters = useRef<(() => void)[]>([]);
  const [previewProgress, setPreviewProgress] = useState<PreviewProgress | null>(null);
  const loadingPreviews = useDelayed(!!previewProgress, 500);
  const reloading = useRef(false);
  // A reload that finished with an error is settled: the agent may commit a repair, while human edits stay disabled.
  const reloadFailed = useRef(false);
  const reloadError = useRef('');
  const inputGeneration = useRef(0);
  const candidateId = useRef<string>(undefined);
  const readyId = useRef<string>(undefined);
  // The last finished render. The Inspector keeps showing its flow positions while an edit re-renders, so lines
  // like "Flow 1 of 2" do not vanish for a moment and shift the panel.
  const [lastReady, setLastReady] = useState<RenderStatus>();
  const [statusMetadata, setStatusMetadata] = useState<{ revision?: string; sheets: Map<string, SheetMetadata> }>(() => ({ sheets: new Map() }));
  const [liveMetadata, setLiveMetadata] = useState<Map<string, RevisionedSheetMetadata>>(() => new Map());
  const liveReadyRef = useRef<{ project: string; spread: string }>(undefined);
  const [liveReady, setLiveReady] = useState<{ project: string; spread: string }>();
  const [stageMetrics, setStageMetrics] = useState<{ width: number; height: number; viewWidth: number; viewHeight: number; sheets: StageSheetRect[] }>({ width: 0, height: 0, viewWidth: 0, viewHeight: 0, sheets: [] });
  const [canvasLabels, setCanvasLabels] = useState<Record<string, string>>({});
  const [renderedRevision, setRenderedRevision] = useState<string>();
  // The layouts of the sheets as the canvas shows them (the cover and the spreads), so the
  // Inspector knows when its targets are another layout's (F-035): right after a layout change, until it has rendered.
  const shownLayouts = useRef<Record<string, string>>({});
  const layoutOf = (item: SpreadState) => JSON.stringify([item.definition, item.pages?.left?.definition, item.pages?.right?.definition]);
  const shownRevision = useRef<string>(undefined);
  const adoptCanvasLabels = () => {
    setCanvasLabels(Object.fromEntries(spreads.map(({ id }, i) => [id, pagesLabel(i) + ' · ' + label(i)])));
    setRenderedRevision(shownRevision.current);
  };
  // A book's first frame usually shows before its template loads. Without this, its labels would keep following the
  // live book, and the first edit would relabel the old artwork before the new frame shows. The frame reports the names
  // its layouts give their pages (`titles`) once it has rendered, after its geometry: the labels take them then.
  useEffect(() => {
    if (template && summary && shownRevision.current === summary.id) adoptCanvasLabels();
  }, [template, lastReady]);
  // The spreads of an edit that changes their order while it saves, for the book it was made on (`base`).
  const [pendingSpreads, setPendingSpreads] = useState<{ base: string; spreads: SpreadState[] }>();
  // A photo taken out of its box, while that edit saves and renders: the frames on show empty the box at once (the
  // book rendered again takes a moment on a long book, during which Backspace seemed to do nothing).
  const [emptiedBox, setEmptiedBox] = useState<EmptiedBox & { regions?: Rect[] }>();
  const format = useMemo(() => formatOf(template), [template]);
  const [hoverEpoch, setHoverEpoch] = useState(0);
  // The inline editor that is open: for a marked node (a target), or for a box or element itself (`owner`).
  // `session` names one opening of an editor: it stays while the node the editor is anchored to is renamed (`key`), so
  // the popover and its unsaved drafts are kept, and changes when the user opens another target.
  const [editing, setEditing] = useState<{ page?: PageSide; spread: string; key: string; session: number; held?: InlineContext; owner?: Owner; panel?: boolean; text?: boolean }>();
  const editorSessions = useRef(0);
  const openEditing = (next: { page?: PageSide; spread: string; key: string; owner?: Owner; panel?: boolean }) => {
    const target = geometry?.targets.find((item) => targetKey(item) === next.key);
    if (target?.inlineText && openTextOwner(target)) return;
    const state = sheetById(next.spread), declared = templateOf(next.spread);
    const text = !!(!next.owner && !next.panel && !holdPreview && render?.state !== 'error' && sheetInteractive(next.spread) && target && textFits(target));
    // A photo's caption (ctx.Caption) has no parameter for the popover: where it cannot be typed on the page, because
    // it is too small, rotated or the book is read-only, it opens Edit Caption… instead (UI-019).
    if (target?.caption !== undefined && (!text || !writable)) { openCaption(target.spread, target.caption, target.page); return; }
    setEditing({ ...next, page: next.page ?? next.owner?.page ?? target?.page, session: ++editorSessions.current, text,
      ...(text && summary && declared && state && target ? { held: { project: summary.project, spread: state, template: declared, target } } : {}) });
  };
  // Crop mode for one photo box. After a commit, `settling` holds the project id the edit started from; the
  // overlay stays until the book has re-rendered, so the frame does not flash back to the old crop.
  // The selected photo, whose crop drags and pinches adjust. `layout` is the spread's layout when it was selected:
  // each layout has its own crop. `saved` holds the project id the last crop edit started from; after the photo is
  // deselected, `settling` keeps its overlay until the book has re-rendered, so the frame does not flash back.
  const [cropping, setCropping] = useState<{ page?: PageSide; spread: string; box: string; layout: string; saved?: string; settling?: string }>();
  const croppingRef = useRef<typeof cropping>(undefined);
  croppingRef.current = cropping;
  // The unsaved placement of a crop gesture on a box the template draws with a render callback, which the book view draws.
  const [cropPreview, setCropPreview] = useState<CropPreview>();
  // A template-supplied editor that is open: an element's, or a document editor opened from a spread.
  const [elementEditor, setElementEditor] = useState<OpenEditor>();
  // Whether an inline editor is showing in place of the artwork it edits, which the book view then hides.
  const [inlineShown, setInlineShown] = useState(false);
  // An inline editor that has closed stays over the page until the book shows its artwork again, so nothing flickers.
  const [leavingEditor, setLeavingEditor] = useState<OpenEditor>();
  // Read by the embedded lifecycle after its async flushes, when the closure's `leavingEditor` would be stale.
  const leavingRef = useRef<typeof leavingEditor>(undefined);
  leavingRef.current = leavingEditor;
  const [showGuides, setShowGuides] = useState(false);
  const [highlight, setHighlight] = useState<string>();
  const [dropTarget, setDropTarget] = useState<string>();
  // Files dragged in from Finder: the label and cursor say whether they will be linked or copied, and what Option changes.
  const fileDrop = useFileDropMode(summary?.project.importMode);
  const [sourceTab, setSourceTab] = useState<SourcesTab>('photo');
  // The strip's filters (ADR 0014, section 5): window state, cleared when another book opens and never saved.
  const [stripFilterState, setStripFilters] = useState<StripFilters>(noStripFilters);
  // Selection is exclusive: a source from the strip, or else the current spread.
  const [selectedSource, setSelectedSource] = useState<SourceRef>();
  const [focusBox, setFocusBox] = useState<{ box: string; at: number }>();
  // The box of the Book check finding being looked at.
  const [found, setFound] = useState<{ spread: string; box: string; page?: PageSide }>();
  const [quick, setShownQuick] = useState<SourceRef>();
  const setQuick = (source: SourceRef | undefined) => { if (source && api?.hostWindow) api.hostWindow.quickLook(source); else setShownQuick(source); };
  const [busy, setBusy] = useState('');
  // The count and Cancel of the task `busy` names, when it reports them (`TaskProgress`).
  const [busyTask, setBusyTask] = useState<TaskProgress>();
  useEffect(() => { if (!busy) setBusyTask(undefined); }, [busy]);
  const [exporting, setExporting] = useState(false);
  // Copy into Book from the asset strip: its progress shows in the status bar, with Cancel, as an export's does.
  const [copying, setCopying] = useState(false);
  const [notice, setNotice] = useState('');
  useEffect(() => {
    if (!notice) return;
    const timer = setTimeout(() => setNotice(''), 4500);
    return () => clearTimeout(timer);
  }, [notice]);
  const [zoom, setZoomState] = useState(1);
  const geometryRef = useRef<BookGeometry>(undefined);
  const liveZoom = useRef(1);
  // The zoom the canvas is laid out at; `liveZoom` runs ahead of it until React renders a change.
  const shownZoom = useRef(1);
  shownZoom.current = zoom;
  const fitAnchor = useRef<ViewAnchor>(undefined);
  const pinchAnchor = useRef<ViewAnchor>(undefined);
  function setZoom(next: number | ((value: number) => number), pinch?: { x: number; y: number; start: boolean }) {
    if (!pinch) canvasGestures.settlePinch();
    const previous = liveZoom.current;
    const value = Math.max(.3, Math.min(3, typeof next === 'function' ? next(previous) : next));
    if (!Number.isFinite(value)) return;
    if (!pinch && previous !== shownZoom.current && value === shownZoom.current) {
      // A pinch settled in this same event and this command returns to the zoom on screen: React renders both as no
      // change, so neither the pinch preview nor the anchors it left wait for a layout.
      canvasGestures.clearPinchPreview();
      pinchAnchor.current = undefined; pendingAnchor.current = undefined;
      if (value === 1) fitAnchor.current = undefined;
      liveZoom.current = value;
      setZoomState(value);
      return;
    }
    if (pinch && (pinch.start || !pinchAnchor.current)) {
      const range = viewport();
      const bounds = canvas.current?.getBoundingClientRect();
      const currentGeo = geometryRef.current;
      pinchAnchor.current = range && bounds && currentGeo ? captureViewAnchor(currentGeo.sheets,
        { x: range.left, y: range.top, width: range.right - range.left, height: range.bottom - range.top }, spreadId, {},
        { x: range.left + pinch.x - bounds.left, y: range.top + pinch.y - bounds.top }) : undefined;
    } else if (!pinch) pinchAnchor.current = undefined;
    if (value === previous) return;
    if (previous === 1 && (!pinch || pinch.start || !fitAnchor.current)) {
      rememberViewAnchor();
      fitAnchor.current = viewAnchor.current;
    }
    if (value === 1 && !pinch && fitAnchor.current) {
      pendingAnchor.current = fitAnchor.current;
      fitAnchor.current = undefined;
    } else if (pinch && pinchAnchor.current) pendingAnchor.current = pinchAnchor.current;
    else preserveViewAnchor();
    liveZoom.current = value;
    setZoomState(value);
  }
  const [textEditing, setTextEditing] = useState(false);
  const [checkRequest, setCheckRequest] = useState(0);
  const [checkScope, setCheckScope] = useState<string>();
  const [controlFocused, setControlFocused] = useState(false);
  const [focusedEditor, setFocusedEditor] = useState<string>();
  const [spreadFocused, setSpreadFocused] = useState(false);
  useEffect(() => {
    const focus = () => setSpreadFocused(!!document.activeElement?.closest('.spread-thumb, .canvas'));
    const pointer = (event: PointerEvent) => setSpreadFocused(event.target instanceof Element && !!event.target.closest('.spread-thumb, .canvas'));
    document.addEventListener('focusin', focus); document.addEventListener('pointerdown', pointer, true);
    return () => { document.removeEventListener('focusin', focus); document.removeEventListener('pointerdown', pointer, true); };
  }, []);
  useEffect(() => {
    const focus = () => {
      const node = document.activeElement;
      setControlFocused(!!node?.closest('input, textarea, select, [contenteditable], iframe, dialog, .edit-popover, .crop-toolbar'));
      setFocusedEditor(focusedEditorLabel(node));
    };
    document.addEventListener('focusin', focus);
    document.addEventListener('focusout', focus);
    focus();
    return () => { document.removeEventListener('focusin', focus); document.removeEventListener('focusout', focus); };
  }, []);

  useEffect(() => {
    const focus = () => setTextEditing(isTextField(document.activeElement));
    const message = (event: MessageEvent) => {
      if (isRenderOrigin(event.origin) && event.data?.type === 'editor-focus' && document.activeElement instanceof HTMLIFrameElement &&
          event.source === document.activeElement.contentWindow) setTextEditing(event.data.text === true);
    };
    document.addEventListener('focusin', focus); document.addEventListener('focusout', focus); window.addEventListener('message', message);
    return () => { document.removeEventListener('focusin', focus); document.removeEventListener('focusout', focus); window.removeEventListener('message', message); };
  }, []);
  const [error, setError] = useState('');
  const [check, setCheck] = useState<BookCheck>();
  const canvas = useRef<HTMLElement>(null);
  const canvasWrap = useRef<HTMLDivElement>(null);
  const stage = useRef<HTMLDivElement>(null);
  const thumbList = useRef<HTMLDivElement>(null);
  const pendingReveal = useRef<string>(undefined);
  const viewAnchor = useRef<ViewAnchor>(undefined);
  const pendingAnchor = useRef<ViewAnchor>(undefined);
  const anchorLayout = useRef<string>(undefined);
  const anchorSize = useRef<string>(undefined);
  const queue = useRef(Promise.resolve());
  const agentLocked = useRef(false);
  // An agent's save is running: 'beside' an open editor whose layout it leaves alone, which stays usable, or with the
  // book to itself ('exclusive'), when the workspace is inert until it finishes.
  const [agentWorking, setAgentWorking] = useState<false | 'beside' | 'exclusive'>(false);
  // The revision an agent's save produced, which the book view renders next. Until it shows, the window says the agent
  // is updating the book, in one status line, and the toolbar stays as it was (F-042).
  const [agentRevision, setAgentRevision] = useState<string>();
  // Edits, imports and history steps made while an agent saves wait for it, then apply to the revision it saved.
  const agentWaiters = useRef<(() => void)[]>([]);
  const agentSettled = () => agentLocked.current && !quitLock.current
    ? new Promise<void>((resolve) => agentWaiters.current.push(resolve)) : Promise.resolve();
  const pendingTasks = useRef(0);
  const quitLock = useRef(false);
  const quitAttempt = useRef(0);
  const [saving, setSaving] = useState(false);
  const workspace = useRef<HTMLDivElement>(null);
  // The window's minimum size follows the shown panels, so collapsing them lets the window get narrower. It waits for a
  // divider drag to end: a new minimum may grow the window, which must not move under the pointer.
  useEffect(() => {
    if (resizing || panelDragging || !api?.setMinimumContentSize) return;
    const chrome = (document.querySelector<HTMLElement>('header.toolbar')?.offsetHeight ?? 44)
      + (document.querySelector<HTMLElement>('footer.status-bar')?.offsetHeight ?? 28);
    void api.setMinimumContentSize(editorMinimumSize(panels, chrome));
  }, [resizing, panelDragging, panels.leftHidden, panels.rightHidden, panels.bottomHidden, panels.leftCompact, panels.rightCompact, panels.bottomCompact, panels.left, panels.right]);
  const [layout, setLayout] = useCanvasLayout(summary?.folder);
  // By the book's own key, as its photo view is: the folder's name alone is shared by books of the same name.
  const [coverShown, setCoverShown] = useCoverShown(summary?.viewKey ?? summary?.folder);
  const columns = layout.mode === 'grid' ? layout.columns : 0;
  const spreads = summary?.project.spreads ?? [];
  // A structural edit (add, delete, move, duplicate) shows at once in the frames on show, before they are replaced:
  // from the edited spreads while the edit saves, then from the saved book until its frames show it.
  const ordered = pendingSpreads && pendingSpreads.base === summary?.id ? pendingSpreads.spreads : spreads;
  // The label of a spread that is not saved yet: its layout's, or the one it copies.
  const pendingLabel = (id: string) => {
    const spread = ordered.find((item) => item.id === id);
    return spread ? sheetLayoutLabel(template?.spreads ?? {}, spread) ?? spread.definition : '';
  };
  const spreadSelection = useListSelection(spreads.map(({ id }) => id), (id) => template?.spreads[spreads.find((spread) => spread.id === id)?.definition ?? '']?.label ?? id);
  const selectedSpreads = spreadSelection.selected.length ? spreadSelection.selected : spreadId ? [spreadId] : [];
  useEffect(() => {
    if (selectedSource) spreadSelection.setSelection([]);
    else if (spreadId && !spreadSelection.selected.includes(spreadId)) spreadSelection.setSelection([spreadId]);
  }, [spreadId, selectedSource, projectInstance]);
  const index = Math.max(0, spreads.findIndex(({ id }) => id === spreadId));
  const spread = spreads[index];
  const selectedPage = spread?.split ? selectedSide ?? 'left' : undefined;
  const selectedState = scopeSpread(spread, selectedPage);
  const layoutFamily = selectedState && template && pickerFamily(template.spreads, selectedState.definition, template.layoutFamilies);
  // What the panel shows for the selected sheet, as the model describes it (ADR 0016): the Book settings and the layout
  // family's axes are drawn from it. Built once per saved book, template content and selection.
  const panelModel = usePanelModel(template, summary?.project, { sheet: spread?.id ?? '', ...(selectedPage ? { page: selectedPage } : {}) });
  const sequence = useMemo(() => template && pageSequence(spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format), [spreads, template]);
  const coverLayouts = useMemo(() => coverLayoutsFor(template?.coverLayouts, template?.formatId ?? ''), [template]);
  const coverGeometry = useMemo(() => {
    if (!template || !sequence || !Object.keys(coverLayouts).length) return;
    const id = template.formatId;
    if (summary?.project.format && Object.keys(template.formats).length && summary.project.format !== id) return;
    const cover = template.coverFormats && Object.hasOwn(template.coverFormats, id) ? template.coverFormats[id] : undefined;
    const geometry = resolveCover({ interior: template.format, cover }, sequence.count);
    return geometry.status === 'unavailable' ? undefined : geometry;
  }, [template, sequence, coverLayouts, summary?.project.format]);
  // The cover is the selected sheet: the Inspector, the outline, Book check and export follow it.
  const coverActive = coverPicked && !!coverGeometry && coverShown && !selectedSource;
  const coverState = summary?.project.cover;
  const coverDefinition = coverState && Object.hasOwn(coverLayouts, coverState.definition) ? coverLayouts[coverState.definition] : undefined;
  // The sheets by ID: a spread, or the cover (`coverInstance`). An edit finds the same sheet in the files with sheetIn.
  const coverAsSheet = useMemo(() => coverSheet(coverState), [coverState]);
  const sheetById = (id: string | undefined) => id === coverInstance ? coverAsSheet : spreads.find((item) => item.id === id);
  // The template a sheet's layouts, boxes and parameters are looked up in: the cover's layouts for the cover.
  const templateOf = (id: string | undefined) => template && sheetTemplate(template, id);
  // The selected sheet, which the Inspector shows and the canvas outlines: the selected spread, or the cover, also before
  // it has a layout. Only what changes the order of the spreads reads `spread`, which stays the last selected spread
  // while the cover is selected, to return to.
  const activeSheet = coverActive ? coverAsSheet ?? emptyCoverSheet : spread;
  const activePage = coverActive ? undefined : selectedPage;
  const activeSide = coverActive ? undefined : selectedSide ?? selectedPage;
  const coverLabel = coverGeometry ? 'Cover' + (coverDefinition ? ' · ' + coverDefinition.label : ' · Choose a layout') + ' · ' +
    [coverGeometry.geometry.sheet.width, coverGeometry.geometry.sheet.height].map((mm) => Number(mm.toFixed(1))).join(' × ') + ' mm' +
    (coverGeometry.status === 'provisional' ? ' · draft size for ' + coverGeometry.previewPages + ' pages' : '') : 'Cover';
  // The native app draws the guides itself, over every sheet of its canvas.
  useEffect(() => {
    if (format) api?.hostWindow?.canvasInfo({ spread: spreadGuides(format), cover: coverGeometry && coverDefinition ? coverGuides(coverGeometry.geometry) : [], coverLabel });
  }, [format, coverGeometry, coverDefinition, coverLabel]);
  const selectionSide = pageSelectionSide(sequence?.spreads[index]?.page ?? {}, selectedSide ?? selectedPage);
  const pageLabels = spreads.map((_, i) => pageLabel(sequence?.spreads[i]?.page ?? {}));
  const reloadBlocks = !!reload && !(quietReload && typeof reload !== 'object');
  const writable = !!summary && !reloadBlocks && !agentWorking;
  // A change is saved, or saved and not yet shown: on a long book with maps, rendering it again takes a second or two.
  // A reload after the book's files changed, such as a template edit, renders the whole book again and redraws its maps.
  const reloadingFiles = !!summary && (reload === 'loading' || reload === 'rendering');
  const agentRendering = !!summary && agentRevision === summary.id && render?.state !== 'ready' && render?.state !== 'error' && !reload;
  const agentActive = !!agentWorking || agentRendering;
  // The agent's revision renders behind the book on show, which stays usable: no progress cursor over it.
  // While previews load, their count says what is going on: the book reloading for some of them every few seconds does not.
  const showingChange = saving || (reloadingFiles && !(photoReload && previewProgress)) || (!!summary && !render && !!lastReady && !reload && !agentRendering);
  const updating = useDelayed(showingChange, 250);
  // A shorter wait for the cursor, which says that something is happening without asking for attention: the book
  // changing, or a task of this window reporting progress, such as Copy into Book while Lightroom renders originals.
  const busyCursor = useDelayed(showingChange || !!busy, 100);
  const updatingText = reloadStage?.text ?? (reloadingFiles ? photoReload ? 'Updating photos from Lightroom…' : 'Updating the book after its files changed…' : 'Updating the book…');
  const agentText = 'Agent is updating the book…';
  const canvasReady = render?.state === 'ready' && !reload;
  const holdPreview = reload === 'loading' || typeof reload === 'object';
  const generation = inputGeneration.current;
  const spreadIndices = useMemo(() => new Map(spreads.map((item, index) => [item.id, index])), [spreads]);
  const tileIds = format ? [...(coverShown && coverGeometry ? [coverInstance] : []), ...ordered.map(item => item.id)] : [];
  const tileOrder = format ? JSON.stringify(tileIds) : '';
  const captureHeight = format && (thumbnailCaptureSize.width - 2 * bookLayout.thumbs.pad) * format.height / format.spreadWidth;
  const batchSize = captureHeight ? Math.floor((thumbnailCaptureSize.height - bookLayout.thumbs.pad) / (captureHeight + bookLayout.thumbs.gap)) : 1;
  const inputs = useMemo(() => summary && template ? thumbnailInputs(summary, template) : undefined, [summary, template]);
  const artworkScope = JSON.stringify([projectInstance, summary?.templateHash, summary?.network]);
  const tilePictures = useThumbnailArtwork(thumbList, thumbsReleased && tileOrder && !holdPreview ? summary?.id : undefined,
    artworkScope, tileOrder,
    Math.max(1, Math.min(maxThumbnailIds, batchSize)), inputs);
  useTileMotion(thumbList, tileOrder);
  const { pictures: canvasPictures, metadata: captureMetadata } = useCanvasArtwork(
    stage, canvas, tileOrder && !holdPreview ? summary?.id : undefined,
    artworkScope, tileOrder, columns ? 4 : 2, columns ? 900 : 2400, inputs,
  );
  useSheetMotion(stage, tileOrder);
  const liveSpread = editing?.spread ?? elementEditor?.spread ?? cropping?.spread ?? (coverPicked && coverShown && coverGeometry ? coverInstance : spread?.id);
  const liveActive = !!liveSpread && (liveSpread !== coverInstance || !!coverDefinition);
  const canvasRevealed = !!summary && (
    (!!canvasPictures && [...canvasPictures.values()].some((picture) => picture.revision === summary.id)) ||
    (liveReady?.project === summary.id && liveReady.spread === liveSpread) ||
    render?.state === 'error' ||
    (canvasReady && !liveActive)
  );
  useEffect(() => {
    if (canvasRevealed) setThumbsReleased(true);
  }, [canvasRevealed]);
  if (liveReadyRef.current && (!liveActive || liveReadyRef.current.spread !== liveSpread)) {
    liveReadyRef.current = undefined;
  }
  useEffect(() => {
    setLiveReady((previous) => previous && (!liveActive || previous.spread !== liveSpread) ? undefined : previous);
  }, [liveActive, liveSpread]);
  const displayedRevisions = useMemo(() => {
    const revisions = new Map<string, string>();
    if (canvasPictures) {
      for (const [id, picture] of canvasPictures) revisions.set(id, picture.revision);
    }
    if (liveActive && liveSpread && liveReady?.spread === liveSpread) {
      revisions.set(liveSpread, liveReady.project);
    }
    return revisions;
  }, [canvasPictures, liveActive, liveSpread, liveReady]);
  const sheetMetadata = useMemo(
    () => mergeSheetMetadata(displayedRevisions, statusMetadata, captureMetadata, liveMetadata),
    [displayedRevisions, statusMetadata, captureMetadata, liveMetadata],
  );
  const sheetInteractive = (id: string | undefined) => {
    if (!summary || !id || holdPreview) return false;
    if (id === coverInstance && !coverDefinition) return readyId.current === summary.id;
    if (liveActive && id === liveSpread) {
      const liveShown = liveReadyRef.current?.spread === id ? liveReadyRef.current.project
        : liveReady?.spread === id ? liveReady.project : undefined;
      if (liveShown !== undefined) return liveShown === summary.id;
    }
    return canvasPictures?.get(id)?.revision === summary.id;
  };
  const geometry = useMemo(
    () => projectStageGeometry(stageMetrics.width, stageMetrics.height, stageMetrics.sheets, sheetMetadata, columns),
    [stageMetrics, sheetMetadata, columns],
  );
  geometryRef.current = geometry;
  const canvasInteractive = canvasReady || (!holdPreview && render?.state !== 'error' && sheetInteractive(liveSpread));
  function thumbRect(id: string) {
    const list = thumbList.current;
    const image = list?.querySelector('.spread-thumb[data-spread="' + CSS.escape(id) + '"] .artwork-preview');
    if (!image || !list) return;
    const box = image.getBoundingClientRect(), origin = list.getBoundingClientRect();
    return { x: box.x - origin.x, y: box.y - origin.y, width: box.width, height: box.height };
  }
  const spreadSelected = !selectedSource;
  // A new spread is outlined once the book view shows it;
  // until then the sheet selected before stays outlined, so the selection never disappears while they update.
  const outlinedSpread = useRef(spreadId);
  const showsSelected = (sheets?: readonly { spread: string }[]) => !!sheets?.some(({ spread }) => spread === spreadId);
  if (showsSelected(geometry?.sheets) || !geometry?.sheets.some(({ spread }) => spread === outlinedSpread.current)) {
    outlinedSpread.current = spreadId;
  }
  const outlined = outlinedSpread.current;
  const awaitingSelection = outlined !== spreadId;
  const canChangeBook = writable && !busy && !exporting;
  const canReorder = canChangeBook && !!template;
  const canMoveSpread = (id: string, target: number) => !!template && !!spreadOrder(spreads, id, target, template);
  const bookOrder = { spreads, template, sequence };
  const commandIds = spreadSelected && !coverActive ? selectedSpreads : [];
  // Selection arrays are rebuilt on every render. Recheck placement only when their contents or the book change.
  const spreadState = useMemo(() => spreadCommandState(bookOrder, spread, commandIds, coverActive),
    [spreads, template, sequence, spread, JSON.stringify(commandIds), coverActive]);
  // This is the render-session ID, regenerated by DocumentSession.activate() on save, history and reload.
  const reorder = useSpreadReorder({ list: thumbList, revision: summary?.id, enabled: canReorder && leftPanel.visible,
    canMove: canMoveSpread, move: moveTo, sheet: thumbRect, swap: (id, page) => swapPagesOf(id, page) });
  // The page of a thumbnail under a pointer, as on the canvas; the label strip below the picture belongs to the spread.
  function thumbPageAt(id: string, event: { clientX: number; clientY: number }) {
    const rect = thumbRect(id);
    const origin = thumbList.current?.getBoundingClientRect();
    if (!rect || !origin) return;
    const x = event.clientX - origin.left, y = event.clientY - origin.top;
    if (y > rect.y + rect.height) return;
    return pageSideAt(rect, sequence?.spreads[spreads.findIndex(item => item.id === id)]?.page ?? {}, x, y);
  }

  function clearCanvasEditors() {
    setCropping(undefined);
    setHoverEpoch(value => value + 1);
    setDropTarget(undefined);
    setHighlight(undefined);
    setFocusBox(undefined);
    pendingMove.current = undefined;
    setMoving(undefined);
  }

  // Tasks wait for a running reload: one that finishes lets them apply to the reloaded book, one that fails refuses them.
  const reloadSettled = () => reloading.current && !reloadFailed.current
    ? new Promise<void>((resolve) => reloadWaiters.current.push(resolve)) : Promise.resolve();
  function settleReload() {
    for (const resolve of reloadWaiters.current.splice(0)) resolve();
  }

  function beginReload(quiet = false) {
    // A quiet change during a reload that greys out the controls joins that reload: it stays greyed out.
    quiet &&= !reloading.current || quietReloading.current;
    quietReloading.current = quiet;
    setQuietReload(quiet);
    // What the user does during a quiet reload applies to the reloaded book, as during an agent's save: only a reload
    // that greys out the controls drops what was asked before it.
    if (!quiet) inputGeneration.current++;
    reloading.current = true;
    reloadFailed.current = false;
    candidateId.current = undefined;
    readyId.current = undefined;
    settleReadyWaiters();
    holdInlineEditor();
    clearCanvasEditors();
    setRender(undefined);
    setReload('loading');
    setReloadEpoch((value) => value + 1);
  }

  function adoptReload(next: ProjectSummary) {
    adopt(next);
    reloadFailed.current = false;
    setReload('rendering');
  }

  function failReload(message: string) {
    reloadFailed.current = true;
    reloadError.current = message;
    setReload({ error: message });
    settleReload();
  }

  function adopt(next: ProjectSummary, reset = false, selected?: string) {
    if (!reset) {
      preserveViewAnchor();
      if (current.current?.project.format !== next.project.format) revealedThumb.current = '';
    }
    const previousSpreads = current.current?.project.spreads ?? [];
    current.current = next;
    api?.hostEdits?.adopted(next);
    candidateId.current = next.id;
    readyId.current = undefined;
    settleReadyWaiters(next.id);
    if (reset) {
      inputGeneration.current++;
      reloading.current = false;
      reloadFailed.current = false;
      settleReload();
      setSelectedSide(undefined);
      setTemplate(undefined);
      setCoverPicked(false);
      setSelectedSource(undefined);
      setQuick(undefined);
      setStripFilters(noStripFilters);
      liveReadyRef.current = undefined;
      setLiveReady(undefined);
      setLastReady(undefined);
      setRenderedRevision(undefined);
      setEditing(undefined);
      setElementEditor(undefined);
      setStatusMetadata({ sheets: new Map() });
      setLiveMetadata(new Map());
      setThumbsReleased(false);
      liveReadyRef.current = undefined;
      setStageMetrics({ width: 0, height: 0, viewWidth: 0, viewHeight: 0, sheets: [] });
      setCheck(undefined);
      setReload(undefined);
      spreadSelection.setSelection([]);
      setProjectInstance((previous) => previous + 1);
      liveZoom.current = 1; setZoomState(1); fitAnchor.current = undefined; pinchAnchor.current = undefined;
      clearCanvasEditors();
      pendingReveal.current = undefined;
      viewAnchor.current = undefined; pendingAnchor.current = undefined;
      revealedThumb.current = '';
      canvas.current?.scrollTo({ top: 0, left: 0 });
    }
    // A book may have no spreads yet; then nothing is selected.
    // A selected sheet that is gone hands the selection to the sheet now in its place, not to the first one.
    const inPlaceOf = (id: string) => {
      const at = previousSpreads.findIndex((spread) => spread.id === id);
      const kept = new Set(next.project.spreads.map(({ id }) => id));
      return at < 0 ? undefined : (previousSpreads.slice(at).find(({ id }) => kept.has(id)) ?? previousSpreads.slice(0, at).findLast(({ id }) => kept.has(id)))?.id;
    };
    setSpreadId((previous) => selected ?? (reset ? next.project.spreads[0]?.id :
      next.project.spreads.find(({ id }) => id === previous)?.id ?? inPlaceOf(previous) ?? next.project.spreads[0]?.id) ?? '');
    if (selected) { pendingReveal.current = selected; if (selected !== spreadId) setSelectedSide(undefined); }
    // The selected sheet is gone (an agent removed it, say): the fallback sheet starts on its default page.
    else if (!next.project.spreads.some(({ id }) => id === spreadId)) setSelectedSide(undefined);
    setRender(undefined);
    setSummary(next);
  }

  // A host that closes the book, or goes on with it, has to know that there are edits it was not asked for yet.
  function countTask(by: 1 | -1) {
    pendingTasks.current += by;
    if (embeddedMode && pendingTasks.current === (by > 0 ? 1 : 0)) window.__imageflowChannel?.event('pending', { active: by > 0 });
  }
  function enqueue(task: () => Promise<void>) {
    countTask(1);
    queue.current = queue.current.then(async () => {
      await reloadSettled();
      setError('');
      setNotice('');
      try {
        await task();
      } catch (error) {
        const message = error instanceof Error ? error.message : 'ImageFlow could not complete the request.';
        // An edit the host has no way to make yet leaves nothing behind that a later finish would have to save.
        const code = (error as { code?: string } | null)?.code;
        if (embeddedMode && code !== unsupportedEdit) queueFailures.current.push({ message, told: !!api?.hostEdits && code !== undefined });
        setError(message);
      } finally {
        setBusy('');
        setExporting(false);
        countTask(-1);
      }
    });
    return queue.current;
  }

  async function persist<T>(operation: () => Promise<T>) {
    setSaving(true);
    try { return await operation(); } finally { setSaving(false); }
  }

  // `notice` may be a function, read after the change ran, for notices that describe what the change found.
  // `operations`: the same change as commands, for a host that edits the book itself (src/host-edits.ts). It refuses an edit
  // without them. Operations that say something of the book, and not only what the user chose, are a function: edits queue, and
  // the book on screen when this one was asked for may be older than the one it changes. `refused` has the words for a refusal
  // that is no failure, by its code.
  function edit(change: (files: ProjectFiles) => void | false, notice?: string | (() => string), selected?: string, canvasId?: string,
    operations?: EditOperations, refused?: (code: string) => string | undefined) {
    let applied = false;
    return enqueue(async () => {
      await agentSettled();
      const before = current.current;
      if (!api || !before || agentLocked.current || reloading.current || generation !== inputGeneration.current ||
          (canvasId && (before.id !== canvasId || readyId.current !== canvasId))) {
        const message = !before ? 'The editor has no open book.'
          : !api ? 'The editor API is not available.'
            : agentLocked.current ? 'The book is being changed by an agent.'
              : reloading.current ? 'The book is reloading; the change was not saved.'
                : generation !== inputGeneration.current ? 'The book changed while the edit was queued; the change was not saved.'
                  : 'The book preview was updating; the change was not saved.';
        if (embeddedMode) queueFailures.current.push({ message, told: !!api?.hostEdits });
        if (api?.hostEdits) setError(message);
        return;
      }
      // The change sees the cover the book shows (withDefaultCover) and a format it switches to gets that format's. What it
      // leaves as the saved book completes to is not written: no `cover` key, no schema bump, and no change on its own account.
      const files = structuredClone({ project: template ? withDefaultCover(before.project, template) : before.project, photoIndex: before.photoIndex });
      if (change(files) === false) return;
      if (template) files.project = storedCover(withDefaultCover(files.project, template), before.project, template);
      if (template) files.project.template.version = template.version;
      if (JSON.stringify(files.project) === JSON.stringify(before.project) &&
          JSON.stringify(files.photoIndex) === JSON.stringify(before.photoIndex)) { applied = true; return; }
      const label = (typeof notice === 'function' ? notice() : notice) ?? 'Book edit';
      if (api.hostEdits) {
        const { hostEdits } = api;
        const asked = typeof operations === 'function' ? operations(files) : operations;
        try { await persist(() => asked && 'caption' in asked ? hostEdits.caption({ ...asked.caption, label }) : hostEdits.request({ operations: asked, label })); }
        catch (error) {
          const words = refused?.((error as { code?: string }).code ?? '');
          if (words === undefined) throw error;
          setNotice(words);
          return;
        }
        if (embeddedMode) queueFailures.current.splice(0);
        setNotice((typeof notice === 'function' ? notice() : notice) ?? '');
        applied = true;
        return;
      }
      // A structural edit shows in the book view and thumbnails while it saves (provisionalOrder).
      const ids = (spreads: readonly { id: string }[]) => spreads.map(({ id }) => id).join(' ');
      const structural = ids(files.project.spreads) !== ids(before.project.spreads);
      if (structural) setPendingSpreads({ base: before.id, spreads: files.project.spreads });
      let result: Awaited<ReturnType<typeof api.saveProject>>;
      try { result = await persist(() => api.saveProject(before.id, files, label)); }
      finally { if (structural) setPendingSpreads((pending) => pending?.base === before.id ? undefined : pending); }
      if ('error' in result) throw new Error(result.error);
      // A save that committed supersedes an earlier interactive failure that has since been recovered from (the
      // retry of a failed field, say): a later finishEditing() or openSpread() must not report an error the book
      // has already moved past. A failure nothing has superseded stays, so it is still reported.
      if (embeddedMode) queueFailures.current.splice(0);
      if (current.current !== before) return;
      adopt(result.value, false, selected);
      setNotice((typeof notice === 'function' ? notice() : notice) ?? '');
      applied = true;
    }).then(() => applied);
  }

  // A change of the host's book: this editor's own, one of the app's controls, or an Undo.
  const onHostChange = useEffectEvent((next: ProjectSummary) => {
    // The book that is loading may be older; the host brings this one after it.
    if (reloading.current || !current.current) return false;
    adopt(next);
    return true;
  });
  useEffect(() => api?.hostEdits?.onChange((next) => onHostChange(next)), [api]);

  function editCanvas(change: Edit, notice?: string | (() => string), operations?: EditOperations, refused?: (code: string) => string | undefined) {
    if (summary && readyId.current === summary.id) return edit(change, notice, undefined, summary.id, operations, refused);
    return Promise.resolve(false);
  }

  function undo(direction: 'undo' | 'redo') {
    const generation = inputGeneration.current;
    enqueue(async () => {
      await agentSettled();
      const before = current.current;
      if (!api || !before || agentLocked.current || reloading.current || generation !== inputGeneration.current) return;
      if (api.hostEdits) { const { hostEdits } = api; return persist(() => hostEdits.history(direction)); }
      const result = await persist(() => api.history(before.id, direction));
      if ('error' in result) throw new Error(result.error);
      if (current.current !== before) return;
      adopt(result.value);

    });
  }

  function importFiles(request: ImportRequest, canvasId?: string) {
    // Without a kind, photos and Markdown are recognised by type; the template's file parameters add the types they accept.
    if (!request.kind && !request.accept) request = { ...request, accept: fileExtensions(template) };
    if (api?.hostWindow && request.target?.box && !request.paths) { api.hostWindow.chooseFiles(request.kind === 'photo' ? 'photo' : 'text', { ...request.target, box: request.target.box }); return; }
    const generation = inputGeneration.current;
    enqueue(async () => {
      await agentSettled();
      const before = current.current;
      if (!api || !before || agentLocked.current || reloading.current || generation !== inputGeneration.current ||
          (canvasId && (before.id !== canvasId || readyId.current !== canvasId))) return;
      setBusy('Importing files…');
      const result = await persist(() => api.importFiles(before.id, request));
      if ('error' in result) throw new Error(result.error);
      if (!result.value || current.current !== before) return;
      // `imported` also names sources the book held already (F-044). An import that added nothing returns the book as
      // it is: adopting it again would wait for a render that never comes, with "Updating the book…" (F-046).
      if (result.value.imported.length && result.value.summary.id !== before.id) adopt(result.value.summary);
      // Imports into the library select the first new source; imports onto a box keep the spread selected.
      if (!request.target && result.value.imported.length) {
        const [first] = result.value.imported;
        // Files for parameters are not photos or texts: the tab stays where it is and nothing is selected.
        const kind = result.value.summary.photoIndex[first] ? 'photo' : result.value.summary.project.texts[first] ? 'text' : undefined;
        if (kind) { setSourceTab(kind); setSelectedSource({ kind, id: first }); }
      }
      setNotice(importFeedback(result.value.imported.length, result.value.counts));
    });
  }

  // Adds a file for a file parameter to the project's registry and resolves to its ID; the caller assigns it as
  // a normal edit, so Undo removes the assignment and keeps the file.
  function importParameterFile(accept: string[], mode?: ImportMode) {
    return importProjectFile(accept, mode).then((imported) => imported?.id);
  }
  // The same, also naming the render session that has the new file, for an element editor frame to read it from.
  function importProjectFile(accept: string[], mode?: ImportMode) {
    const generation = inputGeneration.current;
    return new Promise<{ id: string; project: string } | undefined>((resolve) => enqueue(async () => {
      try {
        await agentSettled();
        const before = current.current;
        if (!api || !before || agentLocked.current || reloading.current || generation !== inputGeneration.current) return resolve(undefined);
        setBusy('Importing file…');
        const result = await persist(() => api.importFiles(before.id, { kind: 'file', accept, mode }));
        if ('error' in result) throw new Error(result.error);
        if (!result.value || current.current !== before) return resolve(undefined);
        setNotice(importFeedback(result.value.imported.length, result.value.counts));
        if (result.value.summary.id !== before.id) adopt(result.value.summary);
        const [id] = result.value.imported;
        resolve(id ? { id, project: result.value.summary.id } : undefined);
      } catch (error) {
        resolve(undefined);
        throw error;
      }
    }));
  }
  // importParameterFile only reads refs, the preload API and state setters, so it may be kept from the first render.
  const projectFiles = useMemo(() => ({ files: summary?.project.files ?? {}, importFile: importParameterFile }), [summary?.project.files]);

  async function showAssets() {
    if (!api) return;
    const accept = fileExtensions(template);
    const result = await api.showAssets(accept);
    if ('error' in result) setError(result.error);
  }

  function present(id: string) {
    if (!api || !summary || editing || cropping || elementEditor) return;
    void api.startPresentation(id).then((result) => { if ('error' in result) setError(result.error); })
      .catch(() => setError('Could not open presentation.'));
  }
  // `surface` exports the content's or the cover's PDF; without it, the selected sheet's.
  function act(command: Command, surface?: 'content' | 'cover') {
    const exportsCover = (surface ?? (coverActive ? 'cover' : 'content')) === 'cover';
    if (isPhotoViewCommand(command)) { photoView.command(command); return; }
    if (command === 'presentation' || command === 'presentation-start') {
      // The cover opens the presentation when the book has one: from the start, or when it is selected.
      const cover = !!coverGeometry && !!coverDefinition;
      present(cover && (coverActive || command === 'presentation-start') ? coverInstance
        : command === 'presentation-start' ? summary?.project.spreads[0]?.id ?? '' : spreadId);
      return;
    }
    if (isSpreadCommand(command)) { runSpread(command, 'menu'); return; }
    if (command === 'book-check') { setCheckScope(coverActive ? coverInstance : undefined); setCheckRequest((value) => value + 1); return; }
    if (command === 'manage-sources' || command === 'save-copy') {
      enqueue(async () => { if (command === 'manage-sources') await showAssets(); else { const result = await api?.saveCopy(); if (result && 'error' in result) setError(result.error); } });
      return;
    }
    if (command === 'toggle-focus-mode') { toggleFocus(); return; }
    const panel = panelCommand(command);
    if (panel) { setPanelMode(panel.side, panel.mode); return; }
    if (command === 'toggle-project' || command === 'toggle-inspector' || command === 'toggle-sources') {
      togglePanel(command === 'toggle-project' ? 'left' : command === 'toggle-inspector' ? 'right' : 'bottom');
      return;
    }
    if (command === 'toggle-guides') { setShowGuides((value) => !value); return; }
    if (command === 'toggle-cover') {
      if (!coverGeometry) return;
      // The frames draw the book again without the cover, or with it; the reading position stays.
      preserveViewAnchor();
      clearCanvasEditors();
      if (coverShown) setCoverPicked(false);
      setCoverShown(!coverShown);
      return;
    }
    if (command === 'layout-vertical' || command === 'layout-grid') {
      changeLayout({ ...layout, mode: command === 'layout-grid' ? 'grid' : 'vertical' });
      return;
    }
    if (isGridColumns(command)) {
      changeLayout({ mode: 'grid', columns: Number(command.slice('grid-columns-'.length)) });
      return;
    }
    if (command === 'undo' || command === 'redo') { if (!textEditing) return undo(command); return; }
    if (command === 'zoom-in') { setZoom((value) => Math.min(3, value * 1.2)); return; }
    if (command === 'zoom-out') { setZoom((value) => Math.max(.3, value / 1.2)); return; }
    if (command === 'zoom-fit') { setZoom(1); return; }
    if (command === 'zoom-actual') {
      // Each sheet is fitted on its own, and the cover may be drawn smaller than the spreads: the selected sheet's size counts.
      const sheet = geometry?.sheets.find(sheet => sheet.spread === activeSheet?.id) ?? geometry?.sheets.find(sheet => sheet.spread !== coverInstance);
      const node = stage.current;
      if (!sheet?.zoom || !node) { setZoom(1); return; }
      // The stage's width follows the zoom, but its padding and gaps keep their size, so a sheet's width is linear in
      // the zoom without being proportional to it: solve for the zoom at which this sheet shows at its actual size.
      const style = getComputedStyle(node);
      const count = columns || 1;
      const column = (node.offsetWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight) - (count - 1) * parseFloat(style.columnGap)) / count;
      const slope = node.offsetWidth / zoom / count * (column > 0 ? sheet.width / column : 1);
      const target = zoom + (sheet.width / sheet.zoom - sheet.width) / slope;
      setZoom(Number.isFinite(target) && target > 0 ? target : 1); return;
    }
    if (command === 'import') return importFiles({});
    if (command === 'copy-assets') {
      edit(({ project }) => { project.importMode = project.importMode === 'link' ? 'copy' : 'link'; }, 'Import policy changed');
      return;
    }
    enqueue(async () => {
      // The toolbar's Export stays enabled while an agent saves beside an editor: it exports the agent's revision
      // once that has rendered (F-042).
      if (command === 'export' || command === 'export-proof') { await agentSettled(); if (current.current) await bookReady(current.current.id); }
      if (!api || agentLocked.current) return;
      const before = current.current;
      if (command === 'export-proof') {
        if (!before || readyId.current !== before.id) return;
        setBusy('Preparing proof…');
        setExporting(true);
        const result = await api.exportBook(before.id, 'proof');
        if ('error' in result) throw new Error(result.error);
        if (!result.value) return;
        // A proof saves whatever it finds: the notice says how much is missing or wrong in it, as Export PDF does.
        setNotice('Proof saved.' + foundText(result.value, 'proof'));
        return;
      }
      if (command === 'export') {
        if (!before || readyId.current !== before.id || (exportsCover && (coverGeometry?.status !== 'ready' ||
          !coverDefinition || (sequence?.issues.length ?? 0) > 0))) return;
        setBusy('Preparing export…');
        setExporting(true);
        const result = await api.exportBook(before.id, exportsCover ? 'cover' : undefined);
        if ('error' in result) throw new Error(result.error);
        if (!result.value) return;
        // The export rendered the whole book; its result is the complete Book check for that project state.
        const { errors, warnings } = result.value;
        setNotice('PDF saved.' + foundText(result.value, 'print'));
        // The content's export checks the spreads only: the cover's findings stay as the book view found them.
        const onCover = ({ cover }: Issue) => !!cover;
        if (!exportsCover && before.id === current.current?.id) setCheck((previous) => ({ id: before.id,
          errors: [...errors, ...(previous?.id === before.id ? previous.errors.filter(onCover) : [])],
          warnings: [...warnings, ...(previous?.id === before.id ? previous.warnings.filter(onCover) : [])] }));
        return;
      }
      if (command === 'reload') {
        if (!before) return;
        beginReload();
        const generation = inputGeneration.current;
        try {
          const result = await api.openProject(command);
          if (generation !== inputGeneration.current || current.current !== before) return;
          if ('error' in result) failReload(result.error);
          else if (result.value) adoptReload(result.value);
          else failReload('Could not reload the book.');
        } catch (error) {
          if (generation === inputGeneration.current && current.current === before) {
            failReload(error instanceof Error ? error.message : 'Could not reload the book.');
          }
        }
        return;
      }
      if (command !== 'new' && command !== 'open') return;
      setBusy(command === 'new' ? 'Creating book…' : 'Opening book…');
      const result = await api.openProject(command);
      if ('error' in result) throw new Error(result.error);
      // New/Open belongs to its own window; this editor keeps its book.
    });
  }

  const viewCommand = (command: Command) => isPhotoViewCommand(command) || command.startsWith('toggle-') || command.startsWith('panel-') || command.startsWith('layout-') || command.startsWith('grid-columns-') || command.startsWith('zoom-') || command === 'book-check' || command === 'presentation' || command === 'presentation-start';
  const onCommand = useEffectEvent((command: Command) => { if (viewCommand(command) || (!busy && !agentLocked.current)) act(command); });
  const onProjectChanged = useEffectEvent((change: ProjectChange) => {
    if ('building' in change) {
      // Later stages of the same reload only say what it is doing now.
      if (!(change.stage && reloading.current && reload === 'loading')) beginReload(!!change.quiet);
      setPhotoReload(!!change.photos);
      setReloadStage(change.stage ? { text: change.stage, ...(change.total ? { done: change.done, total: change.total } : {}) } : undefined);
    }
    else if ('error' in change) {
      if (!reloading.current) beginReload();
      failReload(change.error);
    } else if (!reloading.current && change.value.id === current.current?.id) {
      // The revision on show already: adopting it again would wait for a render that never comes (F-046), say after an
      // import from the Assets window that added nothing while the book changed during its dialog.
      return;
    } else if (!reloading.current && agentLocked.current && !quitLock.current) {
      // An agent's save is a new revision like the editor's own saves, not a reload after the book's files changed:
      // an editor it leaves alone stays open and usable, with its caret, selection and typing (F-042).
      adopt(change.value);
      setAgentRevision(change.value.id);
      setError('');
    } else {
      if (!reloading.current) { beginReload(); setPhotoReload(false); }
      adoptReload(change.value);
      setError('');
    }
  });
  const acquireAgentLease = useEffectEvent((footprint?: AgentFootprint) => {
    // Operations the user cannot finish by closing an editor refuse plainly; only an open editor is named to the agent.
    // A reload after the book's files changed does not refuse (F-041): the main process lets a save start only once the
    // reloaded book is published, and the editor then renders the agent's revision instead. The reload's render may
    // take minutes while macOS reports the window as covered (another app in front), when Chromium throttles it.
    if (pendingTasks.current || busy || reorder.dragging || agentLocked.current) return { busy:
      busy ? busy.replace(/…$/, '').toLowerCase() : reorder.dragging ? 'a drag in the editor'
        : agentLocked.current ? 'another agent change' : 'saving an edit' };
    const typing = focusedEditorLabel(document.activeElement);
    if (editing || elementEditor || cropping || typing) {
      const open = (editing || elementEditor || cropping ? activeEditor : undefined) ?? (typing ? { label: typing } : undefined);
      // A save that leaves the open editor's spread (or page) and the book's settings alone goes through, and the
      // editor stays open and usable while the new revision renders, since its own values did not change (#231,
      // F-042: keepInline). A crop gesture and a focused field are not kept through a new
      // revision, so they still keep the book to themselves.
      // Focus inside the open editor (its text field, its dialog) belongs to it; only a field focused without one blocks.
      if (!open || cropping || (typing && !editing && !elementEditor) || !leavesEditorAlone(footprint, open)) return open ?? false;
      // The editor stays usable while the agent saves (F-042): the workspace is not made inert, which would take the
      // focus, caret and selection from it. What the user saves meanwhile waits for the agent's save (agentSettled).
      agentLocked.current = true;
      setAgentWorking('beside');
      return true;
    }
    // Inert at once: the prop only follows after the next render, and the agent's save starts now.
    agentLocked.current = true;
    if (workspace.current) workspace.current.inert = true;
    setAgentWorking('exclusive');
    return true;
  });
  const finishQuit = useEffectEvent(() => {
    const reloadRunning = reloading.current && !reloadFailed.current;
    if (pendingTasks.current || busy || reloadRunning || editing || elementEditor || cropping || reorder.dragging || agentLocked.current ||
        document.querySelector('.field[aria-invalid="true"], .field[data-pending="true"]')) return false;
    quitLock.current = true;
    agentLocked.current = true;
    if (workspace.current) workspace.current.inert = true;
    return true;
  });
  const prepareQuit = useEffectEvent(async () => {
    const attempt = ++quitAttempt.current;
    // Inspector fields commit on blur. Focus in a saved field, select or harmless dialog isn't a draft.
    const focused = document.activeElement;
    if (focused instanceof HTMLElement && focused.matches('input, textarea, select, [contenteditable="true"]') && !focused.closest('dialog')) focused.blur();
    await queue.current;
    // A book reload (for example after a text was saved) writes nothing and settles on its own, so Quit waits for it
    // rather than refusing. A reload that is still running after the wait refuses as before.
    const deadline = Date.now() + 15_000;
    while (reloading.current && !reloadFailed.current && attempt === quitAttempt.current && Date.now() < deadline) {
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
    await new Promise((resolve) => setTimeout(resolve, 0)); // React publishes validation and save results.
    return attempt === quitAttempt.current && finishQuit();
  });
  // A sheet, or one of its pages, as the operations of src/project-commands.ts name it.
  const addressOf = (id: string, page?: PageSide) => id === coverInstance ? { cover: true } : { spread: id, ...(page ? { page } : {}) };
  // Places sources in the empty matching boxes of a sheet: the selected one, unless a drop names another.
  function placeSources(keys: string[], target = activeSheet?.id ?? '', firstBox?: string, page: PageSide | undefined = target === activeSheet?.id ? activePage : undefined) {
    if (!template || !writable || !summary) return;
    const state = scopeSpread(sheetById(target), page);
    const definition = state && sheetTemplate(template, target).spreads[state.definition];
    if (!definition) return;
    const sources = keys.flatMap<SourceRef>((key) => {
      const [kind, id] = key.split(':');
      return kind === 'photo' && summary.photoIndex[id] ? [{ kind: 'photo' as const, id }] : kind === 'markdown' && summary.project.texts[id] ? [{ kind: 'text' as const, id }] : [];
    });
    // A drop on a photo set (an item or its target, `firstBox`) appends to it; leftover photos go to the first set with room.
    let plan = sourcePlan(definition, state, sources, firstBox);
    if (!plannedCount(plan)) { setNotice(placementNotice(plan, sources.length, target === coverInstance)); return; }
    select(target, false, page);
    const layouts = sheetTemplate(template, target).spreads;
    edit(({ project }) => {
      const sheet = sheetIn(project, target);
      const artwork = editableSpread(sheet, page);
      if (artwork?.definition !== state.definition) return false;
      // A drop before this one may have filled the box since.
      if (api?.hostEdits) plan = sourcePlan(definition, artwork, sources, firstBox);
      applySourcePlan(artwork, plan, layouts, sheet!);
      keepSets(sheet, page, artwork);
    }, () => placementNotice(plan, sources.length, target === coverInstance), undefined, undefined, () => [
      ...plan.boxes.map(({ box, source }) => ({ op: 'assign_source', ...addressOf(target, page), box, kind: source.kind, source: source.id })),
      ...(plan.set ? [{ op: 'add_set_items', ...addressOf(target, page), box: plan.set.id, sources: plan.set.photos }] : []),
    ]);
  }
  const onSourceCommand = useEffectEvent((request: import('./desktop').SourceCommand) => {
    if (request.action === 'jump') select(request.spread);
    else placeSources(request.keys);
  });
  const onPresentationClosed = useEffectEvent((id: string) => {
    if (id === coverInstance || current.current?.project.spreads.some((spread) => spread.id === id)) select(id);
    canvas.current?.focus({ preventScroll: true });
  });
  useEffect(() => {
    if (!api) return;
    const prepare = api.onPrepareQuit(() => prepareQuit());
    const cancelQuit = api.onCancelQuit(() => {
      quitAttempt.current++;
      if (!quitLock.current) return;
      quitLock.current = false;
      agentLocked.current = false;
      if (workspace.current) workspace.current.inert = false;
    });
    const sourceCommand = api.onSourceCommand(onSourceCommand);
    const presentationClosed = api.onPresentationClosed(onPresentationClosed);
    const lease = api.onAgentLease((_id, footprint) => acquireAgentLease(footprint));
    const release = api.onAgentRelease(() => {
      agentLocked.current = quitLock.current;
      if (workspace.current) workspace.current.inert = quitLock.current;
      setAgentWorking(false);
      for (const resolve of agentWaiters.current.splice(0)) resolve();
    });
    const command = api.onCommand((command) => onCommand(command));
    const changed = api.onProjectChanged((change) => onProjectChanged(change));
    // Progress belongs to the import or export that is running. A message can arrive after its task has finished and
    // cleared the status (IPC sends are not ordered with invoke replies); taking it then would leave the book busy,
    // with a spinner that never stops and Quit refused.
    const progress = api.onProgress((value) => { if (!pendingTasks.current) return; const task = taskProgress(value); setBusy(task.text); setBusyTask(task.text ? task : undefined); });
    const appError = api.onAppError(setError);
    const appNotice = api.onAppNotice(setNotice);
    const previews = api.onPreviewProgress(setPreviewProgress);
    let mounted = true;
    void api.currentProject().then((result) => {
      if (!mounted || current.current) return;
      if ('error' in result) setError(result.error);
      else adopt(result.value, true);
    });
    return () => { mounted = false; prepare(); cancelQuit(); sourceCommand(); presentationClosed(); command(); changed(); progress(); lease(); release(); appError(); appNotice(); previews(); };
  }, [api]);

  // Network origins the template declares (ADR 0006): checked once per book and template version (its hash) when it
  // first renders, and again whenever an element editor opens. The user's own books never ask; a book from elsewhere
  // asks once whether to trust it. Newly allowed origins reload the frames so they may reach them.
  const networkAsked = useRef(new Set<string>());
  // Resolves to the project ID to render from now on.
  function decideNetwork(declared: TemplateInfo | undefined, always = false): Promise<string | void> {
    const before = current.current;
    if (!api || !before || !declared?.network?.length) return Promise.resolve(before?.id);
    const key = before.folder + '\n' + (before.templateHash ?? '') + '\n' + declared.network.join(' ');
    if (!always && networkAsked.current.has(key)) return Promise.resolve(before.id);
    networkAsked.current.add(key);
    return api.editorNetwork(before.id, declared.network).then((result) => {
      if (!('value' in result) || !result.value.summary || current.current !== before) return current.current?.id;
      adopt(result.value.summary);
      return result.value.summary.id;
    });
  }

  // Resolves once the book view has rendered revision `id`, or it failed or was replaced.
  const readyWaiters = useRef<{ id: string; resolve: () => void }[]>([]);
  function bookReady(id: string) {
    if (readyId.current === id || candidateId.current !== id) return Promise.resolve();
    return new Promise<void>((resolve) => readyWaiters.current.push({ id, resolve }));
  }
  function settleReadyWaiters(keep?: string) {
    const settled = readyWaiters.current.filter(({ id }) => id !== keep);
    readyWaiters.current = readyWaiters.current.filter(({ id }) => id === keep);
    for (const { resolve } of settled) resolve();
  }
  // The book frame renders every spread, so its status doubles as the book check.
  const acceptCandidate = (id: string) => candidateId.current === id;
  function bookStatus(status: RenderStatus, id: string) {
    if (!acceptCandidate(id)) return;
    api?.reportRendered(id);
    setRender(status);
    if (status.state === 'ready') {
      readyId.current = id;
      shownRevision.current = id;
      if (current.current && current.current.id === id) {
        shownLayouts.current = {
          ...Object.fromEntries(current.current.project.spreads.map((item) => [item.id, layoutOf(item)])),
          [coverInstance]: layoutOf(coverSheet(withDefaultCover(current.current.project, status.template).cover) ?? emptyCoverSheet),
        };
      }

      reloading.current = false;
      reloadFailed.current = false;
      setReload(undefined);
      settleReload();
      setLastReady(status);
      setTemplate(status.template);
      void decideNetwork(status.template);
      setCropping((previous) => previous?.settling && previous.settling !== id ? undefined : previous);
      settleReadyWaiters();
    } else {
      settleReadyWaiters();
      candidateId.current = undefined;
      readyId.current = undefined;
      if (reloading.current) failReload(status.message);
      else inputGeneration.current++;
      holdInlineEditor();
      clearCanvasEditors();
    }
    setCheck(status.state === 'ready' ? { id, errors: status.errors, warnings: status.warnings } :
      { id, errors: [{ message: status.message }], warnings: [] });
  }
  // A book that has not rendered yet takes its template's declarations from the book view as soon as it has loaded the
  // template, so the spread list, Book settings and the Inspector fill in while the spreads still render. The template
  // of a ready render replaces it; a book that shows a template already keeps it until then.
  function bookTemplate(info: TemplateInfo, id: string) {
    if (acceptCandidate(id)) setTemplate((shown) => shown ?? info);
  }
  // Pictures the book view draws after it is ready (ADR 0006): their failures and how many are still drawing.
  function bookPictures(pictures: PictureStatus, id: string) {
    if (!acceptCandidate(id) && readyId.current !== id) return;
    setCheck((previous) => !previous || previous.id !== id ? previous : { ...previous, pictures: pictures.pending,
      errors: [...previous.errors.filter(({ code }) => code !== 'rendered-image-failed' && code !== 'photo-render-failed'), ...pictures.errors] });
  }
  const checkCurrent = !!check && check.id === summary?.id;
  // The book view draws the cover as its first sheet, so its status has the cover's findings too.
  const combinedCheck = check;
  const spreadIssues = new Map<string, 'error' | 'warning'>();
  // An original that is elsewhere marks no spread: nothing is wrong with it while editing (#308).
  const spreadFindings = takeAway({ errors: check?.errors ?? [], warnings: check?.warnings ?? [] });
  for (const [level, list] of [['warning', spreadFindings.warnings], ['error', spreadFindings.errors]] as const) {
    for (const { spread, cover } of list as Issue[]) if (spread || cover) spreadIssues.set(cover ? coverInstance : spread!, level);
  }

  // Scrolls the book vertically so a spread is fully visible. Waits for the next layout if the spread is new.
  function reveal(id: string, instant = false) {
    const sheet = geometry?.sheets.find(({ spread }) => spread === id);
    const view = canvas.current;
    if (!sheet || !view || !stage.current) {
      pendingReveal.current = id;
      return;
    }
    pendingReveal.current = undefined;
    const label = bookLayout.book.gap;
    // A spread that has just appeared, such as a new one, is shown at once with the update rather than scrolled to after it.
    const behavior = instant || matchMedia('(prefers-reduced-motion: reduce)').matches ? 'instant' : 'smooth';
    const top = stage.current.offsetTop + sheet.y;
    if (top - label >= view.scrollTop && top + sheet.height <= view.scrollTop + view.clientHeight) return;
    view.scrollTo({ top: Math.max(0, top - Math.max(label, (view.clientHeight - sheet.height) / 2)), behavior });
  }
  // The visible area in canvas coordinates, which follow the editor zoom.
  function viewport() {
    const view = canvas.current;
    if (!view || !stage.current) return undefined;
    const top = view.scrollTop - stage.current.offsetTop;
    const left = view.scrollLeft - stage.current.offsetLeft;
    return { top, bottom: top + view.clientHeight, left, right: left + view.clientWidth, columns };
  }
  // Subscribe to headless book-wide status, template declarations, normalized metadata and live `<RenderedImage>` checks.
  const handleBookStatusEvent = useEffectEvent((event: BookStatusEvent) => {
    if (event.type === 'template') bookTemplate(event.template, event.project);
    else if (event.type === 'status') {
      if (event.sheets && acceptCandidate(event.project)) {
        setStatusMetadata({ revision: event.project, sheets: new Map(event.sheets.map((sheet) => [sheet.spread, sheet])) });
        setLiveMetadata((previous) => {
          const kept = new Map<string, RevisionedSheetMetadata>();
          const shown = liveReadyRef.current;
          for (const [id, entry] of previous) {
            if (entry.revision === event.project || (shown?.spread === id && shown.project === entry.revision)) kept.set(id, entry);
          }
          return kept;
        });
      }
      bookStatus(event.status, event.project);
    } else if (event.type === 'pictures') {
      bookPictures({ type: 'pictures', pending: event.pending, errors: event.errors }, event.project);
    }
  });
  useEffect(() => api?.onBookStatus((event) => handleBookStatusEvent(event)), [api]);
  useEffect(() => {
    if (summary?.id && !holdPreview && readyId.current !== summary.id) void api?.requestBookStatus(summary.id);
  }, [api, summary?.id, holdPreview]);
  const formatWidthMm = format?.spreadWidth;
  const formatHeightMm = format?.height;
  const coverWidthMm = coverGeometry?.geometry.sheet.width;
  const coverHeightMm = coverGeometry
    ? (!coverDefinition ? Math.min(coverGeometry.geometry.sheet.height, coverPlaceholderHeight) : coverGeometry.geometry.sheet.height)
    : undefined;
  // Measure live CSS Grid sheet rectangles in `stage` coordinates so hit testing, view anchoring and floating editors
  // stay locked to the sheets at every resize, zoom level and column layout.
  const syncStageMetrics = useEffectEvent((force = false) => {
    const node = stage.current;
    if (!node || !formatWidthMm || !formatHeightMm) return;
    const sheets = measureStageSheets(node, formatWidthMm, formatHeightMm, coverWidthMm, coverHeightMm);
    const width = node.offsetWidth, height = node.offsetHeight;
    const viewWidth = canvas.current?.clientWidth ?? 0, viewHeight = canvas.current?.clientHeight ?? 0;
    setStageMetrics((previous) => {
      if (!force && previous.width === width && previous.height === height && previous.viewWidth === viewWidth && previous.viewHeight === viewHeight && previous.sheets.length === sheets.length &&
          previous.sheets.every((s, i) => s.spread === sheets[i].spread && Math.abs(s.x - sheets[i].x) < .25 &&
            Math.abs(s.y - sheets[i].y) < .25 && Math.abs(s.width - sheets[i].width) < .25 && Math.abs(s.height - sheets[i].height) < .25)) {
        return previous;
      }
      return { width, height, viewWidth, viewHeight, sheets };
    });
  });
  useLayoutEffect(() => { syncStageMetrics(); }, [
    projectInstance, !!summary, tileOrder, zoom, columns, formatWidthMm, formatHeightMm, coverWidthMm, coverHeightMm,
  ]);
  function pageMap() {
    return Object.fromEntries(spreads.map((spread, i) => [spread.id, sequence ? pageNumbers(sequence.spreads[i].page) : [i + 1]]));
  }
  function rememberViewAnchor() {
    const range = viewport();
    if (!range || !geometry || pendingAnchor.current) return;
    viewAnchor.current = captureViewAnchor(geometry.sheets, { x: range.left, y: range.top, width: range.right - range.left, height: range.bottom - range.top }, coverActive ? coverInstance : spreadId,
      Object.fromEntries(Object.entries(pageMap()).map(([id, pages]) => [id, pages[0]])));
  }
  function beforePanelChange(side: Parameters<typeof togglePanelState>[0]) {
    // A keyboard toggle can move a field between the toolbar and inspector before it gets a blur.
    const focused = document.activeElement;
    if ((side === 'right' || focusMode) && focused instanceof HTMLElement && focused.closest('.selection-editor, .crop-params, .inline-editor-fields')) focused.blur();
    preserveViewAnchor();
  }
  const toggleFocus = () => { beforePanelChange('right'); focus(); };
  const togglePanel: typeof togglePanelState = side => { beforePanelChange(side); togglePanelState(side); };
  const showPanel: typeof showPanelState = side => { beforePanelChange(side); showPanelState(side); };
  const resizePanel: typeof resizePanelState = (side, size) => { preserveViewAnchor(); resizePanelState(side, size); };
  // Book settings take the height the user gives them above the spread list, up to what leaves the list usable.
  const bookSettings = useSectionOpen('project.settings', false);
  const projectContent = useRef<HTMLDivElement>(null);
  const [settingsMaximum, setSettingsMaximum] = useState(Infinity);
  useLayoutEffect(() => {
    const content = projectContent.current;
    if (!content || !bookSettings[0]) return;
    const measure = () => {
      const body = content.querySelector<HTMLElement>('.document-settings > .panel-section-body');
      const bar = content.querySelector<HTMLElement>('.spread-bar');
      if (!body) return;
      // The list keeps at least 120px; the divider is 6px.
      setSettingsMaximum(Math.max(48, Math.floor(content.getBoundingClientRect().bottom - body.getBoundingClientRect().top - (bar?.offsetHeight ?? 0) - 6 - 120)));
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(content);
    return () => observer.disconnect();
  }, [bookSettings[0], !!summary, !!template]);
  const settingsHeight = Math.min(panels.settings, settingsMaximum);
  const resizeSettings: typeof resizePanelState = (side, size) => resizePanelState(side, Math.min(size, settingsMaximum));
  function preserveViewAnchor() {
    if (pendingAnchor.current) return;
    rememberViewAnchor();
    pendingAnchor.current = viewAnchor.current;
  }
  useLayoutEffect(() => {
    if (!geometry || (geometry.columns ?? 0) !== columns) return;
    const view = canvas.current, sheetStage = stage.current;
    const nextLayout = JSON.stringify(geometry.sheets);
    const nextSize = view?.clientWidth + 'x' + view?.clientHeight;
    const changed = nextLayout !== anchorLayout.current || nextSize !== anchorSize.current;
    anchorLayout.current = nextLayout; anchorSize.current = nextSize;
    if (pendingReveal.current) {
      if (changed || !geometry.sheets.some(({ spread }) => spread === pendingReveal.current)) {
        pendingAnchor.current = undefined;
        reveal(pendingReveal.current, true);
      }
      return;
    } else if (changed && view && sheetStage) {
      const anchor = pendingAnchor.current ?? viewAnchor.current;
      const position = anchor && restoreViewAnchor(anchor, geometry.sheets, { width: view.clientWidth, height: view.clientHeight }, pageMap());
      if (position) view.scrollTo({ top: position.top + sheetStage.offsetTop, left: position.left + sheetStage.offsetLeft, behavior: 'instant' });
    }
    pendingAnchor.current = undefined;
    rememberViewAnchor();
  }, [stageMetrics, columns]);
  function changeLayout(next: CanvasLayout) {
    if (layout.mode === next.mode && layout.columns === next.columns) return;
    preserveViewAnchor();
    setLayout((previous) => previous.mode === next.mode && previous.columns === next.columns ? previous : next);
  }
  // CSS has already resized the sheets when a resize is reported, so the scroll position that keeps the reading place
  // (the layout effect above) has to be set before this frame paints: left to a later render, every frame of a drag
  // shows the book somewhere else first.
  const onResize = useEffectEvent(() => {
    const resized = canvas.current?.clientWidth + 'x' + canvas.current?.clientHeight !== anchorSize.current;
    if (resized) pendingAnchor.current ??= viewAnchor.current;
    flushSync(() => syncStageMetrics(resized));
  });
  // One observer for both, so a resize that changes the canvas and its sheets measures them once. A window resize needs
  // no listener of its own: it reaches the sheets only through the size of the canvas.
  useEffect(() => {
    const observer = new ResizeObserver(() => onResize());
    if (canvas.current) observer.observe(canvas.current);
    if (stage.current) observer.observe(stage.current);
    return () => observer.disconnect();
  }, [projectInstance, !!summary]);
  // The sidebar follows the selection when you select another spread, not on every re-render after an edit,
  // so a list you scrolled elsewhere stays where you left it.
  const revealedThumb = useRef('');
  useEffect(() => {
    // A newly inserted button exists before its preview supplies a position; revealing it then scrolls to the top.
    if (!spreadId || revealedThumb.current === spreadId) return;
    const button = thumbList.current?.querySelector<HTMLElement>('[data-spread="' + CSS.escape(spreadId) + '"]');
    const list = thumbList.current?.parentElement;
    if (!button || !list) return;
    revealIn(list, button);
    revealedThumb.current = spreadId;
  }, [spreadId, tileOrder]);

  // Without a side, reselecting the current sheet keeps its selected page (a click on its label, say); another
  // sheet starts on its default page.
  function select(id: string, scroll = true, side?: PageSide) {
    // Selection is exclusive: a sheet, the cover as much as a spread, takes it from a source of the strip.
    setSelectedSource(undefined);
    if (id === coverInstance) {
      if (!coverGeometry) return;
      // Going to a hidden cover, to a Book check finding on it say, shows it again.
      if (!coverShown) { preserveViewAnchor(); setCoverShown(true); }
      else pendingAnchor.current = undefined;
      setCoverPicked(true);
      if (scroll) reveal(id);
      return;
    }
    setCoverPicked(false);
    pendingAnchor.current = undefined;
    setSpreadId(id);
    setSelectedSide(side ?? (id === spreadId ? selectedSide : undefined));
    if (scroll) reveal(id);
  }

  /** Goes to a Book check finding: its spread and page, with its box outlined in the book and pointed out in the Inspector. */
  function showFinding(issue: Issue | undefined) {
    const owner = issue?.box ?? issue?.element;
    const target = issue?.cover ? coverInstance : issue?.spread;
    setFound(target && owner ? { spread: target, box: owner, page: issue?.page } : undefined);
    if (!issue || !target) return;
    select(target, true, issue.page);
    if (owner) setFocusBox({ box: owner, at: Date.now() });
  }
  /** The page a finding is on, as printed, or the pages of its spread. */
  function findingPages(issue: Issue) {
    if (issue.cover) return 'Cover';
    const at = spreads.findIndex(({ id }) => id === issue.spread);
    if (at < 0) return undefined;
    const page = issue.page && sequence?.spreads[at]?.page[issue.page];
    return page === undefined ? pageLabels[at] : String(page);
  }

  function move(offset: number, id = spread?.id) {
    if (!id) return;
    // Resolve relative moves when their queued edit runs, so quick repeated presses each take one step.
    moveSpread(id, (spreads) => spreads.findIndex((spread) => spread.id === id) + offset);
  }

  function moveTo(id: string, target: number) {
    moveSpread(id, () => target, summary?.id);
  }

  function moveSpread(id: string, position: (spreads: SpreadState[]) => number, revision?: string) {
    if (!canReorder || !template) return;
    let destination = '';
    setSelectedSource(undefined);
    revealedThumb.current = '';
    edit(({ project }) => {
      // Absolute drag destinations belong to one revision; relative moves can follow earlier queued saves.
      if (revision && current.current?.id !== revision) return false;
      const target = position(project.spreads);
      const ordered = spreadOrder(project.spreads, id, target, template);
      if (!ordered) return false;
      project.spreads = ordered;
      const pages = pageSequence(ordered.map((spread) => layoutFootprint(spread, template.spreads)), template.format).spreads[target].page;
      destination = pagesText(pages).toLowerCase();
    }, () => 'Spread moved to ' + destination, id);
  }

  // Starts an empty book: with one layout, or with the template's opening spreads.
  function start(layout?: string) {
    if (!template || spreads.length) return;
    const initial = layout && newEditorSpread(layout, template.spreads, template.format, { index: 0, count: 2 });
    const added = layout ? initial ? [initial] : [] : openingSpreadStates(template);
    if (!added.length) return;
    edit(({ project }) => {
      if (project.spreads.length) return false;
      project.spreads = added;
    }, layout ? 'Added ' + (template.spreads[layout]?.label ?? layout) : "Added the template's opening spreads", added[0].id);
  }

  function add(duplicate = false, spread = spreads[index]) {
    if (!template) return;
    if (!spread) {
      if (!duplicate) start(firstEditorLayouts(template.spreads, template.format)[0]);
      return;
    }
    const position = { index: insertionAfter(spread, spreads, template), count: spreads.length + 1 };
    const eligible = editorLayoutsAt(template.spreads, template.format, position);
    const definition = eligible.find(id => template.spreads[id].span === 'spread') ?? eligible[0];
    // A new spread continues the selected one's layout where it fits, and otherwise takes the first layout that does.
    const next = duplicate ? { ...structuredClone(spread), id: crypto.randomUUID() }
      : continuedSpread(spread, template.spreads, template.format, position) ?? (definition && newEditorSpread(definition, template.spreads, template.format, position));
    if (!next) return;
    edit(({ project }) => {
      if (!project.spreads.some(item => item.id === spread.id)) return false;
      const insert = insertionAfter(spread, project.spreads, template);
      if (insertionProblem(project.spreads, insert, layoutFootprint(next, template.spreads).span, template, layoutFootprint(next, template.spreads).sides)) return false;
      project.spreads.splice(insert, 0, next);
    }, duplicate ? 'Spread duplicated' : 'Spread added', next.id);
  }

  function deleteSelected(ids: string[]) {
    if (!canChangeBook || !ids.length) return;
    // The sheet after the deleted ones then takes the selection (adopt), so the thumbnails stay where the user was.
    edit(({ project }) => { project.spreads = project.spreads.filter(({ id }) => !ids.includes(id)); }, ids.length === 1 ? 'Spread deleted' : ids.length + ' spreads deleted',
      undefined, undefined, ids.map((spread) => ({ op: 'remove_spread', spread })));
    spreadSelection.setSelection([]);
  }
  function duplicateSelected(ids: string[]) {
    if (!canChangeBook || !template) return;
    const copies = new Map(spreads.filter(({ id }) => ids.includes(id)).map((spread) => [spread.id, { ...structuredClone(spread), id: crypto.randomUUID() }]));
    const first = copies.values().next().value;
    edit(({ project }) => { project.spreads = project.spreads.flatMap((spread) => copies.has(spread.id) ? [spread, copies.get(spread.id)!] : [spread]); }, ids.length + ' spreads duplicated', first?.id);
    spreadSelection.setSelection([...copies.values()].map(({ id }) => id));
  }
  function moveSelected(ids: string[], direction: 'up' | 'down' | 'start' | 'end') {
    if (!canReorder || !template) return;
    edit(({ project }) => { const next = spreadSelectionOrder(project.spreads, ids, direction, template); if (!next) return false; project.spreads = next; }, ids.length === 1 ? 'Spread moved' : ids.length + ' spreads moved');
  }
  async function spreadMenu(id: string, ids = spreadSelection.selected.includes(id) ? spreadSelection.selected : [id], side?: PageSide) {
    const selected = spreads.find((spread) => spread.id === id);
    if (!selected || !api || !template) return;
    select(id, false, side);
    const at = spreads.indexOf(selected);
    const state = targetSpreadState(spreadBarState, selected, ids);
    const swappable = commandState('swap-pages', state).enabled;
    const choices = editorLayoutPreviews(template.spreads, selected, template.layoutFamilies ?? {}, template.format, { index: at, count: spreads.length }, side);
    // Grouped as the Book menu is: create, move, layout, check, delete.
    const result = await api.showContextMenu(['add-spread', 'duplicate-spread',
      { type: 'separator' }, 'move-spread-up', 'move-spread-down', 'move-spread-start', 'move-spread-end', ...(swappable ? ['swap-pages' as const] : []),
      ...(choices.length > 1 && ids.length === 1 ? [{ type: 'separator' as const }, { command: 'change-layout' as const, items: choices.map((value) => ({ command: 'change-layout' as const, value, label: template.spreads[value].label, checked: value === (selected.split ? selected.pages?.[side ?? 'left']?.definition : selected.definition) })) }] : []),
      ...(spreadIssues.has(id) ? [{ type: 'separator' as const }, { command: 'book-check' as const, label: 'Check This Spread' }] : []),
      { type: 'separator' }, 'delete-spread'], state);
    if (current.current?.id !== summary?.id) return;
    const command = result?.command;
    if (command === 'change-layout' && result?.value && choices.includes(result.value)) {
      // A host that edits the book says itself what the layout changes.
      // The place in the book decides which page a layout is for: none at the ends of the book.
      if (api.hostWindow) api.hostWindow.chooseLayout(id, result.value, editorLayoutTarget(template.spreads, result.value, template.format, { index: at, count: spreads.length }, side).page);
      else applyEditorLayout(id, result.value, side);
    }
    else if (command && isSpreadCommand(command)) runSpread(command, 'context', { id, ids });
    else if (command === 'book-check') { setCheckScope(id); setCheckRequest((value) => value + 1); }
  }
  async function canvasMenu(event: Pick<React.MouseEvent, 'clientX' | 'clientY' | 'preventDefault'>) {
    event.preventDefault();
    const { sheet, side, top } = locate(event);
    if (!sheet || !summary || !template || !api) return;
    if (!top || top.type === 'element') { await spreadMenu(sheet, [sheet], side); return; }
    select(sheet, false, side);
    const source = boxSource(sheet, top.id, top.page);
    const photo = top.type === 'photo';
    const items: import('./desktop').ContextMenuItem[] = photo ? ['box-replace-photo',
      { command: 'box-adjust-crop', enabled: !!source && !cropBlocked(sheet, top.id, top.page) }, { command: 'box-reset-crop', enabled: !!source },
      ...(source ? ['box-edit-caption' as const] : []), { type: 'separator' }, ...(['box-rotate-left', 'box-rotate-right', 'box-flip-horizontal', 'box-flip-vertical'] as const).map((command) => ({ command, enabled: !!source }))]
      : [...(source ? ['box-edit-text' as const] : []), 'box-replace-text'];
    const entry = source?.kind === 'photo' ? sourceEntries(summary).find(({ key }) => key === 'photo:' + source.id) : undefined;
    if (source) items.push({ type: 'separator' }, 'asset-preview', 'box-show-assets',
      ...(entry && sourceProvider(entry) === 'lightroom' ? [{ command: 'asset-show-lightroom' as const, enabled: showsInLightroom(summary, entry) }] : []),
      ...(entry && sourceProvider(entry) === 'photos' ? [{ command: 'asset-show-photos' as const, enabled: showsInPhotos(summary, entry) }] : []),
      // A text linked from an app's own folder, such as an Obsidian vault, opens there, as from its menu in Assets.
      ...(source?.kind === 'text' && summary.sources?.['markdown:' + source.id]?.openIn
        ? [{ command: 'asset-open-app' as const, label: openInLabel(summary.sources['markdown:' + source.id].openIn!) }] : []),
      // Alone at the end, as Remove from Book is in an asset's menu.
      { type: 'separator' }, photo ? 'box-remove-photo' : 'box-remove-text');
    const result = await api.showContextMenu(items, { ...menuState, editing: false });
    if (!result || current.current?.id !== summary.id) return;
    switch (result.command) {
      // Both choose a file from disk for the box; the book's own photos and texts are chosen in the box's bar.
      case 'box-replace-photo': case 'box-replace-text': importFiles({ kind: photo ? 'photo' : 'markdown', target: { spread: sheet, box: top.id, page: top.page } }); break;
      case 'box-adjust-crop': startCrop(sheet, top.id, top.page); break;
      case 'box-reset-crop': changeSpreadAt(sheet, (spread) => { const box = spread.boxes[top.id]; if (box?.photo) setPlacement(box, spread.definition, centered); }, 'Crop reset', top.page, cropOperations(sheet, top.id, top.page)); break;
      case 'box-edit-caption': openCaption(sheet, top.id, top.page); break;
      case 'box-rotate-left': case 'box-rotate-right': case 'box-flip-horizontal': case 'box-flip-vertical': {
        const by = ({ 'box-rotate-left': 'left', 'box-rotate-right': 'right', 'box-flip-horizontal': 'flip-horizontal', 'box-flip-vertical': 'flip-vertical' } as const)[result.command];
        changeSpreadAt(sheet, (spread) => { const box = spread.boxes[top.id]; if (box?.photo) turn(box, by); }, turnNotice[by], top.page, cropOperations(sheet, top.id, top.page));
        break;
      }
      // The text's own editor, as Edit Text… does in the box's bar and in Assets.
      case 'box-edit-text': if (source?.kind === 'text') void openMarkdown(api, { id: source.id }).then((opened) => { if ('error' in opened) setNotice(opened.error); }, () => setNotice('Could not open the Markdown editor.')); break;
      case 'asset-preview': if (source) setQuick(source); break;
      case 'asset-show-lightroom': if (source) showSource(source, 'show-lightroom'); break;
      case 'asset-show-photos': if (source) showSource(source, 'show-photos'); break;
      case 'asset-open-app': if (source?.kind === 'text') showSource(source, 'open-app'); break;
      case 'box-show-assets': if (source) showInAssets(source); break;
      case 'box-remove-photo': case 'box-remove-text': {
        // A set item goes with its photo (takePhotoOut); a fixed box is emptied.
        const update = (spread: SpreadState) => { if (photo) takePhotoOut(spread, top.id); else spread.boxes[top.id] = boxBase(spread.boxes[top.id]); };
        const notice = (photo ? 'Photo removed from ' : 'Text removed from ') + ownerLabel(sheetById(sheet)!, { type: photo ? 'photo' : 'markdown', id: top.id, page: top.page });
        if (photo) removePhotoAt(sheet, top.id, top.page, update, notice);
        else changeSpreadAt(sheet, update, notice, top.page, [{ op: 'clear_box', ...addressOf(sheet, top.page), box: top.id }]);
        setCropping(undefined);
        break;
      }
    }
  }
  function changeFormat(format: string) {
    // Like the other book settings, the format may change during an agent's save beside the editor: the edit waits for it.
    if (!(settingsWritable && !busy && !exporting) || !template || !Object.hasOwn(template.formats, format)) return;
    if (!template.coverFormats || !Object.hasOwn(template.coverFormats, format)) setCoverPicked(false);
    edit(({ project }) => { project.format = format; }, 'Format changed to ' + template.formats[format]);
  }

  function assign(spread: string, box: string, source: SourceRef, page?: PageSide) {
    const layout = scopeSpread(sheetById(spread), page)?.definition;
    // An edit of the host names the box: a drop just before this one, which the page has yet to draw, is not in its way.
    const apply = api?.hostEdits ? (change: Edit, notice: undefined, operations: EditOperations) => edit(change, notice, undefined, undefined, operations) : editCanvas;
    apply(({ project }) => {
      const state = editableSpread(sheetIn(project, spread), page);
      if (api?.hostEdits && state?.definition !== layout) throw new Error('The page has another layout now; the change was not saved.');
      if (state) state.boxes[box] = { ...boxBase(state.boxes[box]), ...(source.kind === 'photo' ? { photo: source.id } : { text: source.id }) };
    }, undefined, [{ op: 'assign_source', ...addressOf(spread, page), box, kind: source.kind, source: source.id }]);
  }

  // Place kept or replaced content into an explicitly addressed shown box.
  function place(id: string, from: KeptItem, to: ContentTarget, fromCanvas = false) {
    if (!summary || !template) return;
    const sourceSummary = summary;
    const layouts = sheetTemplate(template, id).spreads;
    const sheet = sheetById(id);
    const label = sheet && shownContentTargets(sheet, layouts, from.kind).find(item => item.box === to.box && item.page === to.page)?.label;
    let swapped: string | undefined;
    const { change, operations } = keptEdit(template, id, from, to);
    const placed = (files: ProjectFiles) => {
      const before = scopeSpread(sheetIn(files.project, id), to.page)?.boxes[to.box];
      swapped = before?.photo ?? before?.text;
      return change(files);
    };
    const notice = () => sourceTitle(sourceSummary, from.kind, from.source) + ' placed in ' + (label ?? to.box) +
      (swapped ? '; ' + sourceTitle(sourceSummary, from.kind, swapped) + ' is set aside' : '');
    if (fromCanvas) editCanvas(placed, notice, operations); else edit(placed, notice, undefined, undefined, operations);
    select(id, false, to.page);
    setFocusBox({ box: to.box, at: Date.now() });
  }

  function applyEditorLayout(id: string, definition?: string, side?: PageSide) {
    if (!template || !writable) return;
    const layouts = sheetTemplate(template, id).spreads;
    let consequence = '';
    // The cover has no place among the pages and keeps its content by ID across its layouts: choosing one only names
    // it, and the first one chosen starts the cover's saved state.
    if (id === coverInstance) {
      if (!definition || !Object.hasOwn(layouts, definition) || !summary) return;
      edit(({ project }) => {
        if (project.format !== summary.project.format) return false;
        if (project.cover) project.cover.definition = definition;
        else project.cover = { definition, params: {}, boxes: {}, elements: {} };
      }, 'Cover layout changed', undefined, undefined, [{ op: 'switch_layout', cover: true, definition }]);
    } else edit(({ project }) => {
      const at = project.spreads.findIndex(item => item.id === id);
      const sheet = project.spreads[at];
      if (!sheet) return false;
      const position = { index: at, count: project.spreads.length };
      const target = editorLayoutTarget(layouts, definition, template.format, position, side);
      if (definition === undefined ? !target.page : !editorLayoutChoices(layouts, sheet, template.format, position, side).includes(definition)) return false;
      consequence = describeLayoutChange(switchLayout(sheet, target, layouts));
    }, () => (definition ? layouts[definition].label : 'Blank page') + (consequence ? ' · ' + consequence : ''), undefined, undefined,
    // The place in the book decides which page a layout is for.
    ({ project }) => {
      const { page } = editorLayoutTarget(layouts, definition, template.format, { index: project.spreads.findIndex((item) => item.id === id), count: project.spreads.length }, side);
      return definition ? [{ op: 'switch_layout', ...addressOf(id, page), definition }] : page && [{ op: 'clear_page', spread: id, page }];
    });
    clearCanvasEditors();
    setEditing(undefined);
    setElementEditor(undefined);
    if (id === coverInstance) {
      select(id);
      // Its first layout turns the cover's place into a sheet of its size: the canvas then shows that sheet from its top,
      // not the part of it that lands where the place was.
      if (!coverDefinition) pendingReveal.current = id;
      return;
    }
    const target = editorLayoutTarget(layouts, definition, template.format, { index: spreads.findIndex(item => item.id === id), count: spreads.length }, side);
    select(id, false, target.page ?? side);
  }

  const chooseInspectorLayout = useLiveCallback((definition?: string) => {
    if (activeSheet) applyEditorLayout(activeSheet.id, definition, activeSide);
  });
  // `dragged` is the page dragged onto its facing page in the thumbnails; it stays selected on its new side.
  function swapPagesOf(id: string, dragged?: PageSide) {
    if (!template || !writable || !canSwapPagesOf(bookOrder, id)) return;
    edit(({ project }) => {
      const sheet = project.spreads.find(item => item.id === id);
      if (!sheet || !canSwapPages(sheet, template.spreads)) return false;
      swapPages(sheet);
    }, 'Pages swapped');
    clearCanvasEditors();
    setEditing(undefined);
    setElementEditor(undefined);
    if (dragged) select(id, false, dragged === 'left' ? 'right' : 'left');
  }

  // Finds the spread and box under a pointer. The label strip above each spread belongs to the spread.
  // A click as a fraction of the node it hit, which the inline editor opened from that node receives (see OpenEditor).
  function clickAt(event: { clientX: number; clientY: number; altKey: boolean }, rect: Rect) {
    const bounds = stage.current?.getBoundingClientRect();
    return bounds && rect.width > 0 && rect.height > 0
      ? { ...clickWithin(rect, event.clientX - bounds.left, event.clientY - bounds.top), alt: event.altKey } : undefined;
  }
  function locate(event: { clientX: number; clientY: number }, types?: readonly string[]) {
    const bounds = stage.current?.getBoundingClientRect();
    if (!bounds || !geometry) return {};
    const x = event.clientX - bounds.left;
    const y = event.clientY - bounds.top;
    const inside = (rect: Rect, above = 0) => x >= rect.x && x <= rect.x + rect.width && y >= rect.y - above && y <= rect.y + rect.height;
    const sheetRect = geometry.sheets.find((rect) => inside(rect, bookLayout.book.gap));
    const sheet = sheetRect?.spread;
    const at = spreads.findIndex(item => item.id === sheet);
    const side = sheetRect && pageSideAt(sheetRect, sequence?.spreads[at]?.page ?? {}, x, y);
    if (!sheetInteractive(sheet)) return { sheet, side };
    const wanted = types?.includes(photoMime) ? 'photo' : types?.includes(textMime) ? 'markdown' : undefined;
    const box = geometry.boxes.findLast((rect) => rect.type !== 'element' && (!wanted || rect.type === wanted) && inside(rect));
    // The smallest edit target under the pointer wins, unless a smaller box sits on top of it. Of equal ones, such
    // as two elements at the same place, the one drawn on top (later in the document) wins, like `top` below.
    const area = (rect: Rect) => rect.width * rect.height;
    const target = wanted ? undefined : geometry.targets.map((rect, order) => ({ rect, order })).filter(({ rect }) => inside(rect))
      .sort((a, b) => Math.abs(area(a.rect) - area(b.rect)) < 1 ? b.order - a.order : area(a.rect) - area(b.rect))[0]?.rect;
    const element = wanted ? undefined : geometry.boxes.findLast((rect) => rect.type === 'element' && inside(rect));
    // The box or element drawn on top: geometry lists them in document order, so a later one covers an earlier
    // one (an inset map over a full-bleed photo). Templates that reorder with z-index are not accounted for.
    const top = wanted ? box : geometry.boxes.findLast((rect) => inside(rect));
    // A photo set's drop target (PhotoSetTarget), for photos only: a smaller box drawn over it still wins.
    const shelf = wanted !== 'markdown' ? geometry.setTargets?.findLast((rect) => inside(rect)) : undefined;
    const setTarget = shelf && (!box || area(shelf) <= area(box)) ? shelf : undefined;
    return { sheet, side, box: setTarget ? undefined : box, setTarget, element, top, target: target && (!box || area(target) <= area(box)) ? target : undefined };
  }
  // A photo set: its label in the layout a state shows, and the notice for a drop it had no room for.
  function setDeclaration(spread: string, page: PageSide | undefined, set: string) {
    const declared = templateOf(spread)?.spreads[scopeSpread(sheetById(spread), page)?.definition ?? '']?.boxes[set];
    return declared?.type === 'photoSet' ? declared : undefined;
  }
  const setLabel = (spread: string, page: PageSide | undefined, set: string) => setDeclaration(spread, page, set)?.label ?? set;
  // The photo set of the layout a state shows that box key `box` is an item of, as a drop target.
  function setOf(spread: string, page: PageSide | undefined, box: string) {
    const state = scopeSpread(sheetById(spread), page);
    const set = state && dropSet(templateOf(spread)?.spreads[state.definition] ?? { boxes: {} }, state, box);
    return set === undefined || set === box ? undefined : { spread, page, set };
  }
  const setFullNotice = (spread: string, page: PageSide | undefined, set: string) =>
    placementNotice({ boxes: [], full: { set, label: setLabel(spread, page, set), max: setDeclaration(spread, page, set)?.max ?? 0 } }, 1, false);
  const closeEditor = useCallback(() => setEditing(undefined), []);
  // Tab moves between the edit targets of a spread in reading order.
  function stepEditor(direction: 1 | -1) {
    if (!editing || !geometry || !sheetInteractive(editing.spread)) return;
    const order = geometry.targets.filter(({ spread }) => spread === editing.spread)
      .sort((a, b) => Math.abs(a.y - b.y) > 4 ? a.y - b.y : a.x - b.x);
    const at = order.findIndex((target) => targetKey(target) === editKey);
    const next = order[(at + direction + order.length) % order.length];
    if (next) openEditing({ spread: next.spread, key: targetKey(next) });
    else setEditing(undefined);
  }
  // A box or element is edited through the node it renders: its own target, found by identity (other targets can
  // share its rectangle), when it has parameters or marks; else its rectangle with nothing marked, for the
  // platform's part of the editor. One the layout leaves off the page opens at the spread's corner with its
  // declared parameters.
  function ownerTarget(spread: string, owner: Owner): Target | undefined {
    const type = owner.type === 'element' ? 'element' : 'box';
    const own = geometry?.targets.find((target) => target.spread === spread && target.page === owner.page && target.owner?.type === type && target.owner.id === owner.id);
    if (own) return own;
    const rect = geometry?.boxes.find((box) => box.spread === spread && box.page === owner.page && box.id === owner.id && (box.type === 'element') === (type === 'element'));
    if (rect) return { x: rect.x, y: rect.y, width: rect.width, height: rect.height, spread, page: owner.page, edits: [], occurrence: 0, owner: { type, id: owner.id } };
    const sheet = geometry?.sheets.find((item) => item.spread === spread);
    const layout = templateOf(spread)?.spreads[scopeSpread(sheetById(spread), owner.page)?.definition ?? ''];
    const declared = type === 'element' ? layout?.elements[owner.id] : boxDeclaration(layout, scopeSpread(sheetById(spread), owner.page), owner.id, { beyondMax: true });
    if (!sheet || !declared) return undefined;
    return { x: sheet.x + 12, y: sheet.y + 12, width: 0, height: 0, spread, page: owner.page, occurrence: 0, owner: { type, id: owner.id }, hidden: true,
      edits: ownerEditPaths(type, owner.id, declared.parameters) };
  }
  // Parameters a template marked on a box besides its own, such as a spread setting shown in its caption.
  const attachedEdits = (target: Target | undefined, owner: Owner) =>
    target ? attachedEditPaths(target.edits, { type: owner.type === 'element' ? 'element' : 'box', id: owner.id }) : [];
  const ownerKey = (spread: string, id: string, page?: PageSide) => spread + (page ? '@' + page : '') + '|#' + id;
  // A marked node is found by its key when the editor opens, and afterwards by where it was on its sheet, since a
  // re-render can shift the occurrence numbers of its field. The anchor belongs to one editor session: opening
  // another target, also by Tab, starts from its key again.
  const editAnchor = useRef<{ session: number; at: TargetAnchor }>(undefined);
  const editSheet = editing && geometry?.sheets.find(({ spread }) => spread === editing.spread);
  const editTarget: Target | undefined = editing && (editing.owner ? ownerTarget(editing.spread, editing.owner)
    : geometry && resolveTarget(geometry.targets, editing.key,
      editAnchor.current?.session === editing.session ? editAnchor.current.at : undefined, editSheet));
  // The key of the node the open editor is anchored to, for its outline and for Tab, until `editing` catches up.
  const editKey = editing && !editing.owner && editTarget ? targetKey(editTarget) : editing?.key;
  useEffect(() => {
    if (!editing || editing.owner) editAnchor.current = undefined;
    else if (editTarget && editSheet) editAnchor.current = { session: editing.session, at: targetAnchor(editTarget, editSheet) };
    // Same session, renamed to the node it is now at, so that no other node owns the key it opened with.
    if (editing && !editing.owner && editKey && editKey !== editing.key)
      setEditing((open) => open && open.session === editing.session ? { ...open, key: editKey } : open);
  }, [editing, editTarget, editSheet, editKey]);
  const editSpread = editing && sheetById(editing.spread);
  const editTemplate = editing && templateOf(editing.spread);
  const liveInline = summary && editTemplate && editSpread && editTarget &&
    { project: summary.project, spread: editSpread, template: editTemplate, target: editTarget };
  // The held editor's own values, as the saved book has them now, are the ones it opened with.
  const heldCurrent = !!(editing?.held && liveInline && inlineValues(liveInline) === inlineValues(editing.held));
  const resumeInline = canvasReady && heldCurrent;
  // A new revision that leaves the edited field alone, such as an agent's save on another spread, renders without
  // pausing the editor: its caret, selection and typing stay (F-042). A reload after the book's files changed, or a
  // failed render, still pauses it, as does any change to its own values.
  const keepInline = heldCurrent && !reload && render?.state !== 'error';
  const inline = resumeInline ? liveInline : editing?.held ?? liveInline;
  const textInline = !!(editing?.text && !editing.panel && inline);
  // A text editor holds the target it opened with, but sits where the node is now: the zoom it is scaled by is
  // live, so its stale position would drift off the text after the canvas is zoomed or resized.
  function inlineTextTarget(held: Target, live: Target | undefined): Target {
    return live ? { ...held, x: live.x, y: live.y, width: live.width, height: live.height } : held;
  }
  const [textShown, setTextShown] = useState(false);
  function holdInlineEditor() {
    if (editing && !editing.held && liveInline) setEditing({ ...editing, held: liveInline });
  }
  useEffect(() => {
    if (resumeInline && readyId.current === summary?.id) setEditing((open) => open && !open.text ? { ...open, held: undefined } : open);
  }, [resumeInline, summary?.id]);

  // Flow positions of the last finished render, kept while an edit re-renders so "Flow 1 of 2" does not flicker.
  const readyFlow = render?.state === 'ready' ? render.flow : lastReady?.state === 'ready' ? lastReady.flow : undefined;
  // Edits one spread, if it still exists when the edit applies.
  function changeSpreadAt(id: string, update: (spread: SpreadState) => void, notice?: string, page?: PageSide, operations?: EditOperations) {
    return edit(({ project }) => {
      const sheet = sheetIn(project, id);
      const state = editableSpread(sheet, page);
      if (state) { update(state); keepSets(sheet, page, state); }
    }, notice, undefined, undefined, operations);
  }
  // Takes the photo out of a box, which the frames on show do at once (`emptiedBox`). If the book did not change after
  // all, because the save failed or the edit no longer applied, the photo shows again.
  function removePhotoAt(spread: string, box: string, page: PageSide | undefined, update: (spread: SpreadState) => void, notice: string) {
    const base = current.current?.id;
    if (!base) return;
    // Keep the pending deletion aligned with the previous artwork through any panel resize.
    const sheet = geometry?.sheets.find(item => item.spread === spread);
    const regions = sheet && sheet.width && sheet.height ? geometry?.boxes.filter(item => item.type === 'photo' &&
      item.spread === spread && item.id === box && (!page || item.page === page)).map(item => ({
        x: (item.x - sheet.x) / sheet.width, y: (item.y - sheet.y) / sheet.height,
        width: item.width / sheet.width, height: item.height / sheet.height,
      })) : undefined;
    const emptied = { base, spread, box, regions, ...(page ? { page } : {}) };
    setEmptiedBox(emptied);
    void changeSpreadAt(spread, update, notice, page, [{ op: 'clear_box', ...addressOf(spread, page), box }]).then(() => {
      setEmptiedBox((now) => now !== emptied ? now : current.current?.id === base ? undefined : { ...emptied, saved: true });
    });
  }
  /** What a change of a box did, as a command (BoxContent). */
  const boxOperations = (id: string, page: PageSide | undefined, box: string, operation: BoxOperation): EditOperations => ({ project }) => {
    const state = scopeSpread(sheetIn(project, id), page), one = state && operation(state);
    return one && [{ ...one, ...addressOf(id, page), box }];
  };
  // The same for the spread an inline editor is open on, and only while it shows the layout it opened in.
  function changeSpreadInline(box: string, update: (spread: SpreadState) => void, notice: string, operation: BoxOperation) {
    return editInline(({ project }) => {
      const sheet = sheetIn(project, liveInline?.spread.id);
      const state = editableSpread(sheet, liveInline?.target.page);
      if (state) { update(state); keepSets(sheet, liveInline?.target.page, state); }
    }, notice, liveInline && boxOperations(liveInline.spread.id, liveInline.target.page, box, operation));
  }
  function ownerLabel(spread: SpreadState, owner: Owner) {
    const layout = templateOf(spread.id)?.spreads[scopeSpread(spread, owner.page)?.definition ?? ''];
    // A set item is named by its set and place ("Phone photos 3"), also beyond the set's max.
    return (owner.type === 'element' ? layout?.elements[owner.id]?.label : boxDeclaration(layout, scopeSpread(spread, owner.page), owner.id, { beyondMax: true })?.label) ?? owner.id;
  }

  function editInline(change: Edit, notice?: string, operations?: EditOperations) {
    if (!liveInline || (editing?.held && !resumeInline && !keepInline)) return Promise.resolve(false);
    return edit((files) => {
      const active = sheetIn(files.project, liveInline.spread.id);
      if (editableSpread(active, liveInline.target.page)?.definition === scopeSpread(liveInline.spread, liveInline.target.page)?.definition) change(files);
      // Its popover then keeps what was typed.
      else if (api?.hostEdits) return false;
    }, notice, undefined, undefined, operations);
  }
  const editOwner = editTarget && /^boxes\.([^.]+)\./.exec(editTarget.edits[0])?.[1];
  const editElement = editTarget?.edits.map((path) => /^elements\.([^.]+)\./.exec(path)?.[1]).find(Boolean);
  const editPhotoBox = editOwner && geometry?.boxes.some(({ spread, id, type, page }) => spread === editing?.spread && page === editTarget?.page && id === editOwner && type === 'photo')
    ? editOwner : undefined;

  // Crop mode: the frame comes from the rendered book, the photo size and crop from the project.
  const cropFrame = cropping && geometry?.boxes.find(({ spread, id, page }) => spread === cropping.spread && page === cropping.page && id === cropping.box);
  const cropSheet = cropping && geometry?.sheets.find(({ spread }) => spread === cropping.spread);
  const cropState = cropping && scopeSpread(sheetById(cropping.spread), cropping.page)?.boxes[cropping.box];
  const cropPhoto = cropState?.photo;
  const cropPlacement = cropping && placementIn(cropState, cropping.layout);
  // The photo as the box shows it: turned or mirrored, the crop is measured on the turned picture.
  const cropSize = cropPhoto && summary?.photoSizes[cropPhoto] ? orientedSize(summary.photoSizes[cropPhoto], cropState) : undefined;
  function turnCropped(by: Turn) {
    if (!cropping) return;
    const { spread, box, page } = cropping;
    changeSpreadAt(spread, (state) => { const target = state.boxes[box]; if (target?.photo === cropPhoto) turn(target, by); }, turnNotice[by], page, cropOperations(spread, box, page));
  }
  /** The crop and the turn a change gave the photo of a box: both as they are now, not as they were when the last frame was drawn. */
  function cropOperations(spread: string, box: string, page?: PageSide): EditOperations {
    return ({ project }) => {
      const state = scopeSpread(sheetIn(project, spread), page), changed = state?.boxes[box];
      return changed?.photo ? [{ op: 'set_crop', ...addressOf(spread, page), box, ...placementIn(changed, state!.definition), ...orientationOf(changed) }] : undefined;
    };
  }
  // The sheet as printed, which says how sharp the cropped photo prints: the cover has its own size and output.
  const cropPrint = !cropping ? undefined : cropping.spread === coverInstance ? coverGeometry && { width: coverGeometry.geometry.sheet.width, resolution: coverGeometry.geometry.output.resolution }
    : template && format && { width: format.spreadWidth, resolution: template.format.output.resolution };
  const cropBox = cropping ? boxDeclaration(templateOf(cropping.spread)?.spreads[cropping.layout], scopeSpread(sheetById(cropping.spread), cropping.page), cropping.box) : undefined;
  const cropAttached = cropping && template ? attachedEdits(ownerTarget(cropping.spread, { type: 'photo', id: cropping.box, page: cropping.page }), { type: 'photo', id: cropping.box, page: cropping.page }) : [];
  function cropBlocked(spread: string, box: string, page?: PageSide) {
    if (!sheetInteractive(spread)) return 'The book preview is updating.';
    const state = scopeSpread(sheetById(spread), page)?.boxes[box];
    const frame = geometry?.boxes.find((rect) => rect.spread === spread && rect.page === page && rect.id === box);
    if (!state?.photo || !summary?.photos[state.photo] || !summary.photoSizes[state.photo]) return 'Add a photo to this box first.';
    if (!frame) return 'The book is still rendering.';
    if (!frame.upright) return 'The template rotates or mirrors this frame; use its crop values.';
  }
  // Opens the editor of a box or element where it is on the page. A placed photo is selected to drag and pinch,
  // with its other settings in the crop toolbar; an element with its own editor opens that; anything else opens its
  // popover. The sidebar's list of a spread's boxes and elements opens the same editors, also for empty ones.
  function openOwner(spread: string, owner: Owner) {
    if (!summary || (readyId.current !== summary.id && !sheetInteractive(spread))) {
      setNotice('The book preview is updating; try again in a moment.');
      return;
    }
    // An item beyond its set's `max` is not on the page, so there is no photo to select: its popover opens at once.
    const state = scopeSpread(sheetById(spread), owner.page);
    const layout = templateOf(spread)?.spreads[state?.definition ?? ''];
    const beyondMax = owner.type === 'photo' && !boxDeclaration(layout, state, owner.id) && !!boxDeclaration(layout, state, owner.id, { beyondMax: true });
    if (owner.type === 'photo' && !beyondMax) {
      const blocked = cropBlocked(spread, owner.id, owner.page);
      if (!blocked) {
        startCrop(spread, owner.id, owner.page);
        return;
      }
      // A placed photo that cannot be selected says why; its popover offers the crop as numbers.
      if (boxSource(spread, owner.id, owner.page)) setNotice(blocked);
    }
    if (owner.type === 'element' && openElementEditor(spread, owner.id, owner.page)) return;
    deselectPhoto();
    select(spread, false, owner.page);
    openEditing({ spread, key: ownerKey(spread, owner.id, owner.page), owner });
  }
  // Edit Caption… opens the box's own editor with its caption field in focus: the selected photo's toolbar, or the
  // popover where the photo cannot be selected (UI-014).
  const [captionRequest, setCaptionRequest] = useState<{ spread: string; box: string; page?: PageSide; at: number }>();
  const captionAsked = (spread: string, box: string, page?: PageSide) =>
    captionRequest && captionRequest.spread === spread && captionRequest.box === box && captionRequest.page === page ? captionRequest.at : undefined;
  const askCaption = (spread: string, box: string, page?: PageSide) =>
    setCaptionRequest(last => ({ spread, box, page, at: (last?.at ?? 0) + 1 }));
  // A request belongs to the editor it opened: once another box or nothing is edited, a later return to the box opens
  // its caption only when asked again.
  const editedBox = cropping ? [cropping.spread, cropping.box, cropping.page] : editing?.owner?.type === 'photo' ? [editing.spread, editing.owner.id, editing.page] : undefined;
  useEffect(() => {
    if (captionRequest && (!editedBox || captionAsked(editedBox[0]!, editedBox[1]!, editedBox[2] as PageSide | undefined) === undefined)) setCaptionRequest(undefined);
  }, [JSON.stringify(editedBox), captionRequest]);
  // Whether the template says which boxes print captions; where it does, only those offer Caption… (UI-017). A box that
  // prints its caption with ctx.Caption on the page does, with or without a switch of its own (UI-019).
  const captionBoxes = useMemo(() => declaresCaptionBoxes(template), [template]);
  const captionPrinted = (layout: string | undefined, box: string, spread: string, page?: PageSide) =>
    geometry?.targets.some((target) => target.caption === box && target.spread === spread && target.page === page)
      || printsCaption(captionBoxes, layout === undefined ? undefined : boxDeclaration(templateOf(spread)?.spreads[layout], scopeSpread(sheetById(spread), page), box, { beyondMax: true })?.parameters);
  function openCaption(spread: string, box: string, page?: PageSide) {
    const ready = !!summary && (readyId.current === summary.id || sheetInteractive(spread));
    openOwner(spread, { type: 'photo', id: box, page });
    if (ready) setCaptionRequest((last) => ({ spread, box, page, at: (last?.at ?? 0) + 1 }));
  }
  // Saves the caption of the photo in a box. `layout` is the one the box was shown in: another has other settings.
  function saveCaption(at: { spread: string; box: string; page?: PageSide; layout: string }, photo: string, caption: string) {
    if (!summary) return Promise.resolve(false);
    const parameters = boxDeclaration(templateOf(at.spread)?.spreads[at.layout], scopeSpread(sheetById(at.spread), at.page), at.box, { beyondMax: true })?.parameters;
    const operations: EditOperation[] = [];
    return edit(captionEdit(summary, photo, caption, parameters && { parameters, address: captionAddress(at), find: ({ project }) => {
      const state = editableSpread(sheetIn(project, at.spread), at.page);
      return state?.definition === at.layout ? state.boxes[at.box] : undefined;
    } }, operations), 'Caption updated', undefined, undefined, { caption: { photo, caption, before: printedCaption(summary, photo), ...at, ofPhoto: true } });
  }
  // Opens the popover of a node the template marked, such as a ctx.Text heading, from the sidebar's list.
  function openTarget(target: Target, panel = false) {
    if (target.inlineText && openTextOwner(target)) return;
    if (openDocumentEditor(target)) return;
    deselectPhoto();
    select(target.spread, false, target.page);
    openEditing({ spread: target.spread, key: targetKey(target), panel });
  }
  function openTextOwner(target: Target) {
    const state = scopeSpread(sheetById(target.spread), target.page);
    const declared = templateOf(target.spread);
    const owner = declared && state && target.edits.length === 1 && textEditorOwner(declared, state.definition, target.edits[0]);
    if (!owner) return false;
    const opened = owner.kind === 'element' ? openElementEditor(target.spread, owner.element, target.page) : openDocumentEditor(target);
    if (!opened) setNotice('The book preview is updating; try again in a moment.');
    return true;
  }
  function editorOf(spread: string, element: string, page?: PageSide) {
    const state = scopeSpread(sheetById(spread), page);
    return state && templateOf(spread)?.spreads[state.definition]?.elements[element]?.editor;
  }
  function openElementEditor(spread: string, element: string, page?: PageSide) {
    if (!sheetInteractive(spread) || !editorOf(spread, element, page)) return false;
    setEditing(undefined);
    deselectPhoto();
    select(spread, false, page);
    // Inline when the editor asks for it and the element is on the page, upright and large enough; else the panel.
    setElementEditor({ kind: 'element', spread, element, page,
      presentation: presentationFor(editorOf(spread, element, page)!.presentation, elementRect(geometry, spread, element, page)) });
    return true;
  }
  // A node marked only with document parameters a document editor owns opens that editor, with this spread's context.
  function openDocumentEditor(target: Target, click?: OpenEditor['click']) {
    const editor = template && documentEditorFor(template, target.edits);
    if (!editor) return false;
    const presentation = target.hidden ? 'dialog' : presentationFor(template.editors?.[editor]?.presentation, target);
    return showDocumentEditor(editor, target.spread, target.page, presentation,
      presentation === 'inline' ? { at: targetKey(target), ...(click ? { click } : {}) } : {});
  }
  function showDocumentEditor(editor: string, spread: string, page: PageSide | undefined, presentation: OpenEditor['presentation'],
    anchor: { at?: string; click?: OpenEditor['click'] } = {}) {
    const layout = scopeSpread(sheetById(spread), page)?.definition;
    if (!layout || !sheetInteractive(spread)) return false;
    setEditing(undefined);
    deselectPhoto();
    select(spread, false, page);
    setElementEditor({ kind: 'document', spread, page, layout, editor, presentation, ...anchor });
    return true;
  }
  // An inline document editor follows the marked node it was opened from (see anchoredTarget), and both kinds follow
  // the page as it scrolls, zooms and re-renders.
  const inlineAnchor = useRef<{ open: OpenEditor; at: TargetAnchor }>(undefined);
  const inlineTarget = elementEditor && anchoredTarget(geometry, elementEditor,
    inlineAnchor.current?.open === elementEditor ? inlineAnchor.current.at : undefined);
  const inlineSheet = elementEditor && geometry?.sheets.find(({ spread }) => spread === elementEditor.spread);
  useEffect(() => {
    if (elementEditor && inlineTarget && inlineSheet) inlineAnchor.current = { open: elementEditor, at: targetAnchor(inlineTarget, inlineSheet) };
  }, [elementEditor, inlineTarget, inlineSheet]);
  const placement = elementEditor && inlinePlacement(geometry, elementEditor, inlineTarget);
  const inlineEditing = elementEditor && inlineShown && elementEditor !== leavingEditor ? hiddenOccurrence(elementEditor, inlineTarget)
    : textInline && textShown && inline ? { spread: inline.target.spread, page: inline.target.page, edits: inline.target.edits.join(' '), occurrence: inline.target.occurrence } : undefined;
  const leaveEditor = () => {
    setElementEditor((current) => current === leavingEditor ? undefined : current);
    setLeavingEditor(undefined);
  };
  useEffect(() => {
    if (!leavingEditor) return;
    const timeout = setTimeout(leaveEditor, 800);
    return () => clearTimeout(timeout);
  }, [leavingEditor]);
  function startCrop(spread: string, box: string, page?: PageSide) {
    const blocked = cropBlocked(spread, box, page);
    if (blocked) {
      setNotice(blocked);
      return false;
    }
    const layout = scopeSpread(sheetById(spread), page)?.definition;
    if (!layout) return false;
    setEditing(undefined);
    select(spread, false, page);
    setCropping({ spread, box, layout, page });
    return true;
  }
  // Saves the selected photo's crop; the photo stays selected. The edit compares with the project when it applies,
  // so an unchanged crop saves nothing.
  const placementOnly = ({ centerX, centerY, zoom }: Placement) => ({ centerX, centerY, zoom });
  function saveCrop(placement: Placement, notice = 'Crop updated') {
    if (!cropping || cropping.settling || !cropFrame || !cropPhoto || !summary || reloading.current ||
        generation !== inputGeneration.current) return Promise.resolve(false);
    const size = cropSize;
    if (!size) return Promise.resolve(false);
    const aspect = cropFrame.width / cropFrame.height;
    const normal = (value: Placement) => JSON.stringify(placementOf(getCrop(size, value, aspect), value.zoom));
    const fits = normal(placement) === normal(centered);
    const { spread, box, layout, page } = cropping;
    const saving = edit(({ project }) => {
      const state = editableSpread(sheetIn(project, spread), page);
      const target = state?.boxes[box];
      // Repeated crop edits can queue while an earlier crop renders. Check that this is still the same photo and layout.
      if (target?.photo !== cropPhoto || state?.definition !== layout) return;
      setPlacement(target, layout, fits ? centered : placement);
    }, notice, undefined, undefined, [{ op: 'set_crop', ...addressOf(spread, page), box, ...placementOnly(fits ? centered : placement) }]);
    setCropping({ ...cropping, saved: summary.id });
    return saving;
  }
  // Backspace or Delete on a selected photo (UI-020): the box is emptied as by Remove photo, and the selection ends. The
  // photo stays in the book, unplaced; the caption stays with it.
  function removeCroppedPhoto() {
    if (!cropping || cropping.settling || !cropPhoto) return;
    const { spread, box, layout, page } = cropping;
    const photo = cropPhoto;
    removePhotoAt(spread, box, page, (state) => {
      // As with a crop, the edit may apply after the book changed: only this photo, in this layout, is removed.
      if (state.definition !== layout || state.boxes[box]?.photo !== photo) return;
      takePhotoOut(state, box);
    }, 'Photo removed from ' + (cropBox?.label ?? box));
    setCropping(undefined);
  }
  function deselectPhoto() {
    setCropping((selection) => {
      if (!selection || selection.settling) return selection;
      // Keep the overlay until the book shows the last saved crop.
      const waiting = selection.saved && (selection.saved === current.current?.id || render?.state !== 'ready');
      return waiting ? { ...selection, settling: selection.saved } : undefined;
    });
  }
  // If the save fails, there is no re-render to wait for.
  useEffect(() => {
    if (!cropping?.settling) return;
    const timer = setTimeout(() => setCropping(undefined), 4000);
    return () => clearTimeout(timer);
  }, [cropping?.settling]);

  // Moving placed content: press an unselected photo, or a story box with its own text, and drag it onto another box
  // of the same kind, on this spread or another. The two swap; onto an empty box it moves. A photo's crops were made
  // for the old frame and stay behind. Only the dragged box's text assignment moves, as swap_content does: other boxes
  // the same text continues through keep it, and the text then flows through its boxes in their new order.
  const pendingMove = useRef<{ page?: PageSide; spread: string; box: string; kind: 'photo' | 'text'; source: string; x: number; y: number }>(undefined);
  const moved = useRef(false);
  const [moving, setMoving] = useState<{ kind: 'photo' | 'text'; source: string; x: number; y: number }>();
  // A placed photo dropped on a photo set's target joins the set (dragContent).
  function moveOntoSet(start: NonNullable<typeof pendingMove.current>, at: NonNullable<BookGeometry['setTargets']>[number]) {
    let full: string | undefined;
    const done = () => select(at.spread, false, at.page);
    const saving = editCanvas(({ project }) => {
      const fromSheet = sheetIn(project, start.spread), toSheet = sheetIn(project, at.spread);
      const from = editableSpread(fromSheet, start.page);
      // One state when the photo stays on its spread or page: a page's view is a copy made anew each time, and two copies
      // would read as two states, so a move within a set would not reorder it.
      const to = start.spread === at.spread && start.page === at.page ? from : editableSpread(toSheet, at.page);
      if (from?.boxes[start.box]?.photo !== start.source || !to) return;
      const layouts = templateOf(at.spread)?.spreads ?? {};
      ({ full } = dragContent(from, start.box, to, { set: at.set }, stateLayout(layouts, to.definition), layouts, toSheet!));
      keepSets(fromSheet, start.page, from);
      if (to !== from) keepSets(toSheet, at.page, to);
    }, () => full ? setFullNotice(at.spread, at.page, full) : sourceTitle(summary!, 'photo', start.source) + ' moved to ' + setLabel(at.spread, at.page, at.set),
      [{ op: 'drag_content', from: { ...addressOf(start.spread, start.page), box: start.box }, to: { ...addressOf(at.spread, at.page), set: at.set } }],
      (code) => code === 'SET_FULL' ? setFullNotice(at.spread, at.page, at.set) : undefined);
    // A host may refuse: the selection follows only a drop that was carried out.
    if (api?.hostEdits) void saving.then((applied) => { if (applied) done(); });
    else done();
  }
  const moveDrag = useEffectEvent((event: PointerEvent) => {
    const start = pendingMove.current;
    if (!start || readyId.current !== summary?.id) return;
    if (!moving && Math.hypot(event.clientX - start.x, event.clientY - start.y) < 6) return;
    if (!moving) api?.hostEdits?.carrying({ kind: start.kind, source: start.source, spread: start.spread, page: start.page, box: start.box });
    setMoving({ kind: start.kind, source: start.source, x: event.clientX, y: event.clientY });
    const { box, setTarget } = locate(event, [start.kind === 'photo' ? photoMime : textMime]);
    setDropTarget(setTarget ? setTargetKey(setTarget) : box && !(box.spread === start.spread && box.page === start.page && box.id === start.box) ? box.spread + ':' + (box.page ? box.page + ':' : '') + box.id : undefined);
    // Near the top or bottom of the canvas, scroll it so another spread can be reached.
    const bounds = canvas.current?.getBoundingClientRect();
    if (bounds) {
      const edge = event.clientY < bounds.top + 48 ? -1 : event.clientY > bounds.bottom - 48 ? 1 : 0;
      if (edge) canvas.current!.scrollBy({ top: edge * 24 });
    }
  });
  const moveDrop = useEffectEvent((event: PointerEvent) => {
    const start = pendingMove.current;
    pendingMove.current = undefined;
    if (!start || !moving) return;
    setMoving(undefined);
    api?.hostEdits?.carrying();
    setDropTarget(undefined);
    // The click that follows this pointerup is part of the move.
    moved.current = true;
    setTimeout(() => { moved.current = false; });
    const { box, setTarget } = locate(event, [start.kind === 'photo' ? photoMime : textMime]);
    if (!summary || (start.kind === 'photo' && setTarget)) { if (summary && setTarget) moveOntoSet(start, setTarget); return; }
    if (!box || box.type !== (start.kind === 'photo' ? 'photo' : 'markdown') ||
        (box.spread === start.spread && box.page === start.page && box.id === start.box)) return;
    const target = { spread: box.spread, box: box.id, page: box.page };
    const toState = scopeSpread(sheetById(target.spread), target.page);
    const label = boxDeclaration(templateOf(target.spread)?.spreads[toState?.definition ?? ''], toState, target.box)?.label ?? target.box;
    let swapped: string | undefined, full: string | undefined;
    const saving = editCanvas(({ project }) => {
      const fromSheet = sheetIn(project, start.spread), toSheet = sheetIn(project, target.spread);
      const from = editableSpread(fromSheet, start.page);
      // One state when the content stays on its spread or page (see moveOntoSet).
      const to = start.spread === target.spread && start.page === target.page ? from : editableSpread(toSheet, target.page);
      if (from?.boxes[start.box]?.[start.kind] !== start.source || !to) return;
      if (start.kind === 'text') { swapped = swapContent(from, start.box, to, target.box); return; }
      // Photos follow the photo set rules (dragContent); between fixed boxes it is swapContent.
      const layouts = templateOf(target.spread)?.spreads ?? {};
      ({ swapped, full } = dragContent(from, start.box, to, { box: target.box }, stateLayout(layouts, to.definition), layouts, toSheet!));
      keepSets(fromSheet, start.page, from);
      if (to !== from) keepSets(toSheet, target.page, to);
    }, () => full ? setFullNotice(target.spread, target.page, full) : sourceTitle(summary, start.kind, start.source) + (swapped ? ' and ' + sourceTitle(summary, start.kind, swapped) + ' swapped' :
      ' moved to ' + label), [{ op: start.kind === 'photo' ? 'drag_content' : 'swap_content', from: { ...addressOf(start.spread, start.page), box: start.box },
      to: { ...addressOf(target.spread, target.page), box: target.box } }], (code) => {
      const set = code === 'SET_FULL' ? setOf(target.spread, target.page, target.box) : undefined;
      return set && setFullNotice(set.spread, set.page, set.set);
    });
    const done = () => {
      select(target.spread, false, target.page);
      setFocusBox({ box: target.box, at: Date.now() });
    };
    if (api?.hostEdits) void saving.then((applied) => { if (applied) done(); });
    else done();
  });
  useEffect(() => {
    const move = (event: PointerEvent) => moveDrag(event);
    const up = (event: PointerEvent) => moveDrop(event);
    const cancel = () => {
      pendingMove.current = undefined;
      api?.hostEdits?.carrying();
      setMoving(undefined);
      setDropTarget(undefined);
    };
    window.addEventListener('pointermove', move);
    window.addEventListener('pointerup', up);
    window.addEventListener('pointercancel', cancel);
    return () => {
      window.removeEventListener('pointermove', move);
      window.removeEventListener('pointerup', up);
      window.removeEventListener('pointercancel', cancel);
    };
  }, []);

  // Changing a spread's layout (including by Undo) ends crop mode and closes the edit popover on that spread, so
  // neither saves into a layout it was not opened for. Element editors notice through their own stale check.
  const layouts = useRef(new Map<string, string>());
  useEffect(() => {
    const key = (id: string, page?: PageSide) => id + (page ? '@' + page : '');
    const next = new Map([...spreads, ...(coverAsSheet ? [coverAsSheet] : [])].flatMap(sheet => shownLayoutStates(sheet).map(({ page, state }) => [key(sheet.id, page), state.definition] as const)));
    const previous = layouts.current;
    const changed = (id: string, page?: PageSide) => previous.has(key(id, page)) && previous.get(key(id, page)) !== next.get(key(id, page));
    setCropping(crop => crop && changed(crop.spread, crop.page) ? undefined : crop);
    setEditing(open => open && !open.held && changed(open.spread, open.page) ? undefined : open);
    layouts.current = next;
  }, [spreads, coverAsSheet]);
  // An editor whose spread was deleted closes, as does a document editor whose spread switched layout and so lost
  // the node it was opened from. Reordering keeps it open; its context follows.
  useEffect(() => {
    setElementEditor((open) => open && summary && editorTargetGone(summary.project, open) ? undefined : open);
  }, [spreads, coverState]);

  function drop(event: DragEvent<HTMLElement>) {
    event.preventDefault();
    setDropTarget(undefined);
    fileDrop.done();
    if (event.dataTransfer.types.includes(spreadMime)) return;
    if (!api || !writable || busy || !summary) return;
    const located = locate(event, event.dataTransfer.types);
    if (event.dataTransfer.types.includes(layoutMime)) {
      if (readyId.current !== summary.id && !sheetInteractive(located.sheet)) return;
      const { sheet, side } = locate(event);
      const definition = event.dataTransfer.getData(layoutMime);
      if (sheet && template && (definition === '__blank__' || Object.hasOwn(sheetTemplate(template, sheet).spreads, definition))) applyEditorLayout(sheet, definition === '__blank__' ? undefined : definition, side);
      return;
    }
    if (located.sheet ? !sheetInteractive(located.sheet) : readyId.current !== summary.id) return;
    if (event.dataTransfer.types.includes(photosMime)) {
      const { sheet, box, setTarget } = locate(event, event.dataTransfer.types);
      try {
        const ids: unknown = JSON.parse(event.dataTransfer.getData(photosMime));
        if (sheet && Array.isArray(ids) && ids.length <= 1000 && ids.every((id) => typeof id === 'string')) {
          placeSources(ids.map((id) => 'photo:' + id), sheet, setTarget?.set ?? box?.id, setTarget ? setTarget.page : box?.page);
        }
      } catch { setNotice('Could not read the selected photos.'); }
      return;
    }

    // By what is dragged, as dragover located it: a text over a set's target lands on the Markdown box beneath it.
    const { box, setTarget } = locate(event, event.dataTransfer.types);
    // The photo set a drop lands on, on its target or one of its items: photos dropped there are appended (issue 423).
    const onSet = setTarget ?? (box?.type === 'photo' ? setOf(box.spread, box.page, box.id) : undefined);
    // Kept content dropped on its own spread moves; dropped on another spread it is another use of its source.
    const kept = event.dataTransfer.getData(keptMime);
    // Kept content is placed in a fixed box. On a photo set of its own spread, target or item alike, it stays kept: adding
    // it there would show the photo twice once its layout returns.
    if (kept && onSet && (JSON.parse(kept) as { spread: string }).spread === onSet.spread) {
      setNotice('Content set aside goes in a box, not in a photo set.');
      return;
    }
    if (kept && box && box.type !== 'element') {
      const origin = JSON.parse(kept) as KeptItem & { spread: string };
      if (origin.spread === box.spread) {
        const { spread: _spread, box: _box, ...item } = origin as typeof origin & { box?: string };
        place(origin.spread, item, { box: box.id, page: box.page }, true);
        return;
      }
    }
    const photoId = event.dataTransfer.getData(photoMime);
    const textId = event.dataTransfer.getData(textMime);
    if (photoId || textId) {
      if (photoId && onSet && summary.photoIndex[photoId]) placeSources(['photo:' + photoId], onSet.spread, onSet.set, onSet.page);
      else if (photoId && box?.type === 'photo' && summary.photoIndex[photoId]) assign(box.spread, box.id, { kind: 'photo', id: photoId }, box.page);
      if (textId && box?.type === 'markdown' && summary.project.texts[textId]) assign(box.spread, box.id, { kind: 'text', id: textId }, box.page);
      if (box) select(box.spread, false, box.page);
      return;
    }
    const paths = api.pathsForFiles([...event.dataTransfer.files]);
    if (!paths.length) return;
    const kind = onSet ? 'photo' : box?.type === 'markdown' ? 'markdown' : box?.type === 'photo' ? 'photo' : undefined;
    if (onSet) select(onSet.spread, false, onSet.page);
    else if (box) select(box.spread, false, box.page);
    // Files dropped on a photo set are imported into the set (its ID as the target box), never over an item.
    importFiles({ kind, paths, target: onSet ? { spread: onSet.spread, box: onSet.set, ...(onSet.page ? { page: onSet.page } : {}) }
      : box && box.type !== 'element' ? { spread: box.spread, box: box.id, page: box.page } : undefined,
      mode: optionDropMode(event, summary.project.importMode) }, summary.id);
  }

  // Clicking a box shows its source in the source inspector; double-clicking opens Quick Look.
  function boxSource(spread: string, box: string, page?: PageSide): SourceRef | undefined {
    const state = scopeSpread(sheetById(spread), page)?.boxes[box];
    if (state?.photo) return { kind: 'photo', id: state.photo };
    if (state?.text) return { kind: 'text', id: state.text };
  }
  function choose(source: SourceRef) {
    setSelectedSource(source);
    setSourceTab(source.kind);
  }
  // Show in Assets: the strip opens with the asset selected and in view, so what of its filter hides it is cleared.
  function showInAssets(source: SourceRef) {
    if (api?.hostWindow) { api.hostWindow.show(source, 'show-assets'); return; }
    choose(source);
    if (summary) setStripFilters((filters) => ({ ...filters, [source.kind]: filterShowing(summary, source.kind, source.id, filters[source.kind], usage) }));
    showPanel('bottom');
  }

  function navigateQuick(step: number) {
    if (!quick) return;
    const at = quickItems.findIndex(({ id }) => id === quick.id);
    const next = quickItems[at + step];
    if (!next) return;
    const source = { kind: quick.kind, id: next.id };
    setQuick(source);
    choose(source);
  }
  const presentKey = useEffectEvent((event: globalThis.KeyboardEvent) => {
    if (event.defaultPrevented || !event.shiftKey || event.code !== 'KeyW' || event.metaKey || event.ctrlKey ||
        controlFocused || editing || cropping || elementEditor || quick || (event.target instanceof Element && event.target.closest('input, textarea, select, [contenteditable], iframe, dialog'))) return;
    event.preventDefault(); act(event.altKey ? 'presentation-start' : 'presentation');
  });
  useEffect(() => {
    window.addEventListener('keydown', presentKey);
    return () => window.removeEventListener('keydown', presentKey);
  }, []);
  // Space opens Quick Look for the selected source unless a control has focus.
  const onSpace = useEffectEvent((event: globalThis.KeyboardEvent) => {
    if (event.key !== ' ' || event.defaultPrevented || quick || !summary) return;
    const target = event.target as HTMLElement;
    if (target.closest('input, textarea, select, button, [contenteditable], dialog, [role="option"]')) return;
    if (!selectedSource) return;
    event.preventDefault();
    setQuick(selectedSource);
  });
  useEffect(() => {
    const listener = (event: globalThis.KeyboardEvent) => onSpace(event);
    window.addEventListener('keydown', listener);
    return () => window.removeEventListener('keydown', listener);
  }, []);

  function spreadDeleteKey(event: KeyboardEvent) {
    if (!['Backspace', 'Delete'].includes(event.key) || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey || event.defaultPrevented) return;
    const target = event.target as HTMLElement;
    if (target.closest('input, textarea, select, [contenteditable]') || !target.closest('.spread-thumb, .canvas')) return;
    if (!composingKey(event.nativeEvent) && runSpread('delete-spread', 'menu')) event.preventDefault();
  }

  const canvasGestures = useCanvasGestures({ canvas, stage, instance: projectInstance,
    active: canvasInteractive && !editing && !cropping && !elementEditor && !quick,
    zoom, zoomAt: (factor, point) => setZoom((value) => value * factor, point),
    fit: () => setZoom(1), scrolling: () => {
      // A zoom still waiting for its layout keeps its anchor: a scroll just after a pinch would otherwise drop it.
      if (liveZoom.current !== shownZoom.current) return;
      pendingAnchor.current = undefined; pinchAnchor.current = undefined;
    } });

  // Left/right follow pages; up/down follow sheets or rows in the grid.
  function canvasArrowKeys(event: KeyboardEvent<HTMLElement>) {
    if (event.defaultPrevented || event.metaKey || event.altKey || event.ctrlKey || event.shiftKey || !spreadSelected || !spread) return;
    if ((event.target as HTMLElement).closest('input, textarea, select, button, [contenteditable], dialog')) return;
    if (editing || cropping || elementEditor || quick) return;
    // The native app decides which sheet is open.
    if (api?.hostWindow) {
      const key = ({ ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right' } as const)[event.key];
      if (key) { event.preventDefault(); api.hostWindow.arrowKey(key); }
      return;
    }
    // The cover is the sheet before the first spread: the arrows step onto it and off it.
    if (coverActive) {
      if (event.key === 'ArrowDown' || event.key === 'ArrowRight') { event.preventDefault(); select(spreads[0].id); }
      return;
    }
    const toCover = () => { if (coverGeometry && coverShown) { event.preventDefault(); select(coverInstance); } };
    if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
      const next = stepPageSelection(spreads.map((item, i) => ({ id: item.id, page: sequence?.spreads[i]?.page ?? {} })),
        { spread: spread.id, side: selectedSide }, event.key === 'ArrowLeft' ? -1 : 1);
      if (next) { event.preventDefault(); select(next.spread, true, next.side); }
      else if (event.key === 'ArrowLeft' && index === 0) toCover();
      return;
    }
    const step = columns
      ? { ArrowUp: -columns, ArrowDown: columns }[event.key]
      : { ArrowUp: -1, ArrowDown: 1 }[event.key];
    const next = step && spreads[index + step];
    if (!next) { if (step && step < 0 && index + step < 0) toCover(); return; }
    event.preventDefault();
    select(next.id);
  }

  function thumbKeys(event: KeyboardEvent<HTMLElement>) {
    spreadDeleteKey(event);
    if (event.defaultPrevented) return;
    const focusThumb = (id: string) => thumbList.current?.querySelector<HTMLElement>('[data-spread="' + CSS.escape(id) + '"]')?.focus();
    // The cover is the sheet before the first spread, in this list as on the canvas: the arrows step off it onto the
    // first spread, whichever spread was selected before it. It is not one of the spreads a range or a move takes.
    if (coverActive) {
      const forward = !event.metaKey && !event.altKey && !event.ctrlKey && !event.shiftKey && (event.key === 'ArrowDown' || event.key === 'ArrowRight');
      if (forward && spreads[0]) { event.preventDefault(); select(spreads[0].id); focusThumb(spreads[0].id); }
      return;
    }
    if ((event.shiftKey && ['ArrowUp', 'ArrowDown', 'Home', 'End'].includes(event.key)) || ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'a')) {
      spreadSelection.key(event);
      const focused = (document.activeElement as HTMLElement)?.dataset.spread;
      if (focused) select(focused);
      return;
    }
    // The Book menu's proposed move shortcuts (#50) also work while a thumbnail has focus.
    if (event.metaKey && event.altKey && !event.shiftKey && !event.ctrlKey && ['ArrowUp', 'ArrowDown'].includes(event.key)) {
      if (composingKey(event.nativeEvent)) return;
      const focused = (event.target as HTMLElement).closest<HTMLElement>('.spread-thumb')?.dataset.spread;
      const target = focused && selectedSpreads.length <= 1 ? { id: focused, ids: [focused] } : undefined;
      if (runSpread(event.key === 'ArrowUp' ? 'move-spread-up' : 'move-spread-down', 'menu', target)) event.preventDefault();
      return;
    }
    if (event.metaKey || event.altKey || event.ctrlKey) return;
    const step = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[event.key];
    const next = step && spreads[index + step];
    if (!next) {
      // Before the first spread is the cover, where the list shows it.
      if (step === -1 && index === 0 && spread && coverGeometry && coverShown) { event.preventDefault(); select(coverInstance); focusThumb(coverInstance); }
      return;
    }
    event.preventDefault();
    select(next.id);
    focusThumb(next.id);
  }

  const coverBoxIds = useMemo(() => coverGeometry && coverDefinition ? Object.keys(coverDefinition.boxes) : undefined, [coverGeometry, coverDefinition]);
  const usage = useMemo(() => summary ? assetUsage(summary, pageLabels, coverBoxIds ?? null, template?.spreads) : { photo: {}, text: {} },
    [summary, pageLabels.join(), coverBoxIds, template?.spreads]);
  // A source that left the book takes its Source pill along, and a provider with no photo left its filters.
  const stripFilters = useMemo(() => summary ? fitStripFilters(summary, stripFilterState) : stripFilterState, [summary, stripFilterState]);
  useEffect(() => { if (stripFilters !== stripFilterState) setStripFilters(stripFilters); }, [stripFilters]);
  const setStripFilter = useLiveCallback((kind: SourceKind, filter: PhotoFilter) => setStripFilters((filters) => ({ ...filters, [kind]: filter })));
  // Quick Look steps through what the strip shows, filtered; a source the filter hides gets the whole list.
  const quickItems = useMemo(() => summary && quick ? quickLookList(summary, quick, photoView.value,
    filteredSourceList(summary, quick.kind, photoView.value, stripFilters[quick.kind], usage)) : [], [summary, quick, photoView.value, stripFilters, usage]);
  const layoutBoxes = useMemo(() => template && Object.fromEntries(Object.entries(template.spreads).map(([id, { boxes }]) =>
    [id, { boxes: Object.fromEntries(Object.entries(boxes).map(([box, declared]) =>
      [box, declared.type === 'photoSet' && declared.max !== undefined ? { type: declared.type, max: declared.max } : { type: declared.type }])) }])), [template?.spreads]);
  // The box a Book check finding is about stays outlined while it is looked at.
  const foundBox = found && found.spread === activeSheet?.id ? geometry?.boxes.find(({ spread: owner, id, page }) => owner === found.spread && id === found.box && page === found.page) : undefined;
  const activeBox = dropTarget ? geometry?.boxes.find(({ spread, id, page }) => spread + ':' + (page ? page + ':' : '') + id === dropTarget) ??
      geometry?.setTargets?.find((rect) => setTargetKey(rect) === dropTarget) :
    highlight ? geometry?.boxes.find(({ spread: owner, id, page }) => owner === activeSheet?.id && id === highlight && page === activePage) : foundBox;
  const selectedSheetId = spreadSelected ? (coverActive ? coverInstance : spread?.id) : undefined;
  const selectionPages = sequence?.spreads[index]?.page;
  const selectedLayoutMode = spread?.split ? 'pages' : selectionPages?.left !== undefined && selectionPages?.right !== undefined ? 'spread' : 'page';
  // The thumbnails show the selected page of a spread shown as pages as the book view does, with its facing page.
  const showPageSelection = spreadSelected && !coverActive && selectedLayoutMode === 'pages' && selectionSide && selectedSpreads.length <= 1 && !reorder.indicator?.swap;
  const previewError = typeof reload === 'object' ? reload.error : render?.state === 'error' ? render.message : '';
  const issue = previewError || error;
  // Agent activity shows in the status bar, not over the page (F-042).
  const previewNotice = previewError ? (geometry ? 'Showing the last successful preview' : 'Book preview unavailable') : '';
  // A book that takes long to show says so: one message in one place from the window opening until its first pages
  // show, whether the book is still loading or already rendering, and none at all for a book that opens quickly.
  const openingLong = useDelayed(!geometry && !previewNotice && !(!summary && error), 2000);
  const blockedInline = editing?.held && !resumeInline && !keepInline && (canvasReady
    ? 'This field changed while you were editing. Close it and open the field again to continue.'
    : 'Editing is paused while the preview is out of date.');
  // The agent's revision exports once it has rendered (the export waits for it).
  const exportReady = (canvasReady || agentRendering) && !busy;
  const canExport = exportReady && (coverActive
    ? coverGeometry?.status === 'ready' && !!coverDefinition && !sequence?.issues.length
    : spreads.length > 0);
  const canProof = exportReady && spreads.length > 0;
  let activeEditor: ActiveBookEditor | undefined;
  if (editing) {
    const field = editTarget?.edits.join(', ') || editing.held?.target.edits.join(', ') || editing.owner?.id;
    activeEditor = { label: editing.text ? 'text editor' : 'parameter editor', spread: editing.spread, page: editing.page, field };
  } else if (elementEditor) {
    activeEditor = { label: elementEditor.kind === 'element' ? 'element editor' : 'document editor',
      spread: elementEditor.spread, page: elementEditor.page, field: elementEditor.kind === 'element' ? elementEditor.element : elementEditor.editor };
  } else if (cropping) {
    activeEditor = { label: 'crop editor', spread: cropping.spread, page: cropping.page, field: cropping.box };
  } else if (focusedEditor) activeEditor = { label: focusedEditor };
  const photoProviders = useMemo(() => summary && bookPhotoProviders(summary), [summary?.sources, summary?.photoIndex]);
  const editorOpen = !!editing || !!cropping || !!elementEditor || !!quick;
  const menuState: BookMenuState = { importMode: summary?.project.importMode, document: !!summary, ...spreadState,
    enabled: { ...spreadState.enabled, 'delete-spread': spreadState.enabled['delete-spread'] && spreadFocused },
    editing: controlFocused || editorOpen, textEditing,
    writable, busy: !!busy || exporting || reloadBlocks || !!agentWorking, history: summary?.history,
    canExport, canProof,
    focusMode, panelModes, sidebar: !panels.leftHidden, inspector: !panels.rightHidden, sources: !panels.bottomHidden, guides: showGuides, layout, zoom, selectedSpread: spreadId, photoView: photoView.value,
    saving, activeEditor, photoProviders, canPresent: !editorOpen, view: coverGeometry ? (coverActive ? 'cover' : 'content') : undefined, coverShown: coverGeometry ? coverShown : undefined, coverBoxIds, layoutBoxes,
    pageLabels: Object.fromEntries(spreads.map(({ id }, i) => [id, pageLabels[i]])) };
  // Clicking a spread action is intentional even when a field had focus. Active editors and Quick Look
  // still own their edits. Native shortcuts additionally require keyboard focus to be outside fields.
  const spreadBarState = { ...menuState, ...spreadState, editing: editorOpen };
  function targetSpreadState(base: BookMenuState, anchor: SpreadState, ids: string[]) {
    return { ...base, ...spreadCommandState(bookOrder, anchor, ids), selectedSpread: anchor.id };
  }

  // Native menus can return after another render. Keep the clicked target, but recheck eligibility against
  // the live book and editor state. Relative moves still resolve against the latest queued edit.
  const runSpread = useLiveCallback((command: SpreadCommand, source: 'menu' | 'bar' | 'context', target?: { id: string; ids: string[] }) => {
    const ids = target?.ids ?? commandIds;
    const anchor = target ? spreads.find(({ id }) => id === target.id) : spread;
    if (target && !anchor) return false;
    const base = source === 'menu' ? menuState : spreadBarState;
    const state = target && anchor ? targetSpreadState(base, anchor, ids) : base;
    if (!commandState(command, state).enabled) return false;
    if (api?.spreadCommand && anchor) {
      void api.spreadCommand(command, anchor.id);
      return true;
    }
    switch (command) {
      case 'add-spread': add(false, anchor); break;
      case 'duplicate-spread':
        if (ids.length > 1) duplicateSelected(ids);
        else add(true, spreads.find(({ id }) => id === ids[0]));
        break;
      case 'delete-spread': deleteSelected(ids); break;
      case 'move-spread-up':
      case 'move-spread-down':
        if (ids.length === 1) move(command === 'move-spread-up' ? -1 : 1, ids[0]);
        else moveSelected(ids, command === 'move-spread-up' ? 'up' : 'down');
        break;
      case 'move-spread-start': moveSelected(ids, 'start'); break;
      case 'move-spread-end': moveSelected(ids, 'end'); break;
      case 'swap-pages': swapPagesOf(ids[0]); break;
    }
    return true;
  });
  const menuKey = JSON.stringify(menuState);
  useEffect(() => { void api?.setBookMenuState(menuState); }, [api, menuKey]);
  // What the native Mac shell asks of the page, to hold back reloads for previews that would throw away what the user is
  // doing (the Electron session reads the same from the menu state): an open editor (inline text, crop, element, parameter)
  // or a drag of a spread. Not `textEditing`: it follows focus events, which an editor that closes while it holds the
  // focus does not send, so it can stay set with nothing left to protect.
  const userEditing = activeEditor?.label ?? (reorder.dragging ? 'a drag' : '');
  const editingReport = JSON.stringify({ active: !!userEditing, ...activeEditor });
  useEffect(() => {
    if (!embeddedMode) return;
    (window as unknown as { __imageflowEditing?: string }).__imageflowEditing = userEditing;
    window.__imageflowChannel?.event('editing', JSON.parse(editingReport));
  }, [userEditing, editingReport]);
  // An agent's save beside an open editor leaves the toolbar as it was: Undo, Redo, Export and Book settings wait for
  // it (agentSettled), so they need not grey out and back with every save (F-042). The menus still refuse meanwhile.
  const quietAgent = agentWorking === 'beside' || agentRendering;
  const settingsWritable = writable || (quietAgent && agentWorking !== 'exclusive' && !!summary && !reloadBlocks);
  const toolbarState: BookMenuState = quietAgent ? { ...menuState, writable: settingsWritable, busy: !!busy || exporting || reloadBlocks } : menuState;
  const undoCommand = commandState('undo', toolbarState), redoCommand = commandState('redo', toolbarState);
  const pdfCommand = commandState('export', toolbarState);
  const pdfLabel = pdfCommand.label;
  // The export menu exports either PDF, whichever sheet is selected, once the book has rendered, as the button does.
  const contentExportable = exportReady && spreads.length > 0;
  const coverExportable = exportReady && !!coverGeometry && coverGeometry.status === 'ready' && !!coverDefinition && !sequence?.issues.length;

  // The Book check and export report a saved format the template no longer includes.
  // A template with one fixed format offers no choices and ignores the saved one.
  const missingFormat = !!template && Object.keys(template.formats).length > 0 && !!summary?.project.format &&
    !Object.hasOwn(template.formats, summary.project.format);
  // A sheet's name: the one its layout gives it (`title`, such as a calendar page's month) in the last finished render,
  // else its layout's label.
  const titles = lastReady?.state === 'ready' ? lastReady.titles : undefined;
  const label = (i: number) => (spreads[i] && titles && Object.hasOwn(titles, spreads[i].id) ? titles[spreads[i].id] : undefined) ??
    sheetLayoutLabel(template?.spreads, spreads[i]) ?? 'Spread ' + (i + 1);
  const pagesLabel = (i: number) => (pageLabels[i].includes('–') ? 'Pages ' : 'Page ') + pageLabels[i];

  const chooseSource = useLiveCallback(choose);
  const adoptSource = useLiveCallback((next: ProjectSummary) => adopt(next));
  // Asset actions from the strip's menu run as tasks of this window, so the status bar shows their progress (Copy into
  // Book renders Lightroom originals, which takes a while) and the book stays busy until they finish.
  const runSourceAction = useLiveCallback((request: SourceAction) => new Promise<void>((resolve) => enqueue(async () => {
    const copy = request.action === 'copy' || request.action === 'collect';
    if (copy) setCopying(true);
    try {
      if (!api) return;
      const response = await api.sourceAction(request);
      if ('error' in response) throw new Error(response.error);
      if (response.value.summary.id !== current.current?.id) adoptSource(response.value.summary);
      if (response.value.message) setNotice(response.value.message);
    } finally { if (copy) setCopying(false); resolve(); }
  })));
  function showSource(source: SourceRef, action: 'show-lightroom' | 'show-photos' | 'open-app') {
    if (api?.hostWindow) api.hostWindow.show(source, action);
    else void runSourceAction({ action, keys: [(source.kind === 'photo' ? 'photo:' : 'markdown:') + source.id] });
  }
  const importSources = useLiveCallback(act);
  const importSourcePaths = useLiveCallback((files: File[], mode?: ImportMode) => {
    const paths = api?.pathsForFiles(files) ?? [];
    if (paths.length) importFiles({ paths, mode });
  });
  // The Assets tab lists the files of the template's file parameters, and imports only files of those types.
  const fileTypes = useMemo(() => fileExtensions(template), [template]);
  const importFileRequest = useLiveCallback((files?: File[], mode?: ImportMode) => {
    const paths = files && api?.pathsForFiles(files);
    if (files && !paths?.length) return;
    importFiles({ kind: 'file', accept: fileTypes, mode, ...(paths ? { paths } : {}) });
  });
  const updatePhotoView = useLiveCallback(photoView.update);
  const commandPhotoView = useLiveCallback(photoView.command);
  const customPhotoView = useLiveCallback(photoView.custom);
  const sourcesView = useMemo(() => ({ value: photoView.value, update: updatePhotoView, command: commandPhotoView, custom: customPhotoView, dialog: false }),
    [photoView.value, updatePhotoView, commandPhotoView, customPhotoView]);
  const editFromPanel = useLiveCallback(edit);
  const selectFromPanel = useLiveCallback(select);
  const quickSource = useLiveCallback(() => { if (selectedSource) setQuick(selectedSource); });
  const openInspectorOwner = useLiveCallback((owner: Parameters<typeof openOwner>[1]) => {
    if (activeSheet) { reveal(activeSheet.id); openOwner(activeSheet.id, { ...owner, page: activePage }); }
  });
  const openInspectorTarget = useLiveCallback((target: InspectorTarget) => {
    const live = geometry?.targets.find(item => targetKey(item) === targetKey(target));
    if (live) { reveal(live.spread); openTarget(live, true); }
  });
  const placeInspector = useLiveCallback((from: KeptItem, to: ContentTarget) => { if (activeSheet) place(activeSheet.id, from, to); });
  // Selecting the source shows its details, caption included, in the Inspector; the Assets panel opens on it.
  const showInspectorSource = useLiveCallback((source: SourceRef, action: 'preview' | 'assets') => {
    if (action === 'preview') setQuick(source);
    else showInAssets(source);
  });
  const editInspectorCaption = useLiveCallback((box: string) => { if (activeSheet) { reveal(activeSheet.id); openCaption(activeSheet.id, box, activePage); } });
  const targetsKey = JSON.stringify(inspectorTargets(geometry?.targets ?? [], activeSheet?.id, activePage));
  const panelTargets: InspectorTarget[] = useMemo(() => JSON.parse(targetsKey), [targetsKey]);
  const targetsStale = !!activeSheet && (!sheetInteractive(activeSheet.id) || shownLayouts.current[activeSheet.id] !== layoutOf(activeSheet));
  // The native app draws the Inspector itself, for whichever page of the sheet it likes. While the sheet is stale it keeps what it was told.
  const marksKey = embeddedMode && activeSheet && geometry && !targetsStale ? JSON.stringify({ spread: activeSheet.id,
    places: (activeSheet.split ? ['left', 'right'] as const : [undefined]).flatMap((side) => {
      const layout = side ? activeSheet.pages?.[side]?.definition : activeSheet.definition;
      return layout ? [{ ...(side ? { page: side } : {}), layout, targets: inspectorTargets(geometry.targets, activeSheet.id, side)
        .map(({ edits, occurrence, order, owner }) => ({ edits, occurrence, order, ...(owner ? { owner: { type: owner.type, id: owner.id } } : {}) })) }] : [];
    }) } satisfies PageEvents['marks']) : undefined;
  // The page draws no outline of its own there (live-editor.mjs), so that it is as thick at every zoom.
  // A text that is typed can be higher than it was in the last render.
  const [typedHeight, setTypedHeight] = useState(0);
  const typesOnPage = embeddedMode && textInline && textShown;
  useEffect(() => {
    const box = typesOnPage && stage.current?.querySelector<HTMLElement>('.inline-text-editor');
    if (!box) return setTypedHeight(0);
    const observer = new ResizeObserver(() => setTypedHeight(box.offsetHeight));
    observer.observe(box);
    return () => observer.disconnect();
  }, [typesOnPage, editing?.session]);
  const editedAt = elementEditor?.spread ?? cropping?.spread ?? editing?.spread;
  const editedKey = embeddedMode && selectedSheetId ? JSON.stringify({ spread: editedAt ?? selectedSheetId,
    place: editedPlace(geometry, editedAt, elementEditor ? elementEditor === leavingEditor ? undefined : (elementEditor.kind === 'element' ? elementRect(geometry, elementEditor.spread, elementEditor.element, elementEditor.page) : inlineTarget)
      : cropping ? (cropping.settling ? undefined : cropFrame)
        : editTarget && { ...editTarget, height: Math.max(editTarget.height, typedHeight * (editSheet?.zoom ?? 1)) }) } satisfies PageEvents['edited']) : undefined;
  const shownSide = coverActive ? undefined : selectionSide;
  useEffect(() => {
    if (embeddedMode && selectedSheetId) window.__imageflowChannel?.event('selection', { spread: activeSheet?.id ?? selectedSheetId, ...(shownSide ? { page: shownSide } : {}) });
  }, [activeSheet?.id, selectedSheetId, shownSide]);
  useEffect(() => { if (error) api?.hostWindow?.notice(error, true); }, [error]);
  useEffect(() => { if (notice) api?.hostWindow?.notice(notice, false); }, [notice]);
  useEffect(() => { if (marksKey) window.__imageflowChannel?.event('marks', JSON.parse(marksKey)); }, [marksKey]);
  useEffect(() => { if (editedKey) window.__imageflowChannel?.event('edited', JSON.parse(editedKey)); }, [editedKey]);
  // It lists the sheets itself too, but only the template knows their names. They are of the app's own revision of the book. The frame runs the template's code.
  const tellNames = (names: Record<string, string>, id: string) => {
    const book = current.current, revision = book?.id === id ? book.followed?.revision : undefined;
    if (!book || !revision || !names || typeof names !== 'object') return;
    window.__imageflowChannel?.event('names', { revision, names: Object.fromEntries(book.project.spreads
      .filter(({ id: sheet }) => Object.hasOwn(names, sheet) && typeof names[sheet] === 'string').map(({ id: sheet }) => [sheet, names[sheet].slice(0, 1000)])) });
  };
  const sourcesPanel = useMemo(() => (summary && <Sources view={sourcesView} summary={summary} tab={sourceTab} setTab={setSourceTab}
          selected={selectedSource ? { [selectedSource.kind]: selectedSource.id } : {}} choose={chooseSource}
          failure={setError} changed={adoptSource} sourceAction={runSourceAction} usage={usage} writable={writable} busy={!!busy} importSources={importSources} quickLook={setQuick}
          importPaths={importSourcePaths} fileTypes={fileTypes} importFileRequest={importFileRequest} filters={stripFilters} setFilter={setStripFilter} />),
    [summary, sourcesView, sourceTab, selectedSource, usage, writable, busy, chooseSource, adoptSource, importSources, importSourcePaths, fileTypes, importFileRequest, stripFilters, setStripFilter]);
  // The template is known before the book has rendered once (bookTemplate). Meanwhile the Inspector's layout previews
  // wait: they share the book view's render process, and would hold up the book they preview.
  const awaitingFirstRender = !lastReady && render?.state !== 'error';
  // Keep the inspector tied to the open editor without passing changing canvas geometry into the panel.
  const selectedCrop = cropping?.settling ? undefined : cropping;
  const currentEditor = selectedCrop ?? editing;
  const onActivePage = (editor: { spread: string; page?: PageSide }) =>
    editor.spread === activeSheet?.id && editor.page === activePage;
  let currentContent: string | undefined;
  if (currentEditor && onActivePage(currentEditor)) {
    if (selectedCrop) currentContent = 'photo:' + selectedCrop.box;
    else if (editing?.owner) currentContent = editing.owner.type + ':' + editing.owner.id;
    else if (inline) currentContent = 'field:' + inline.target.edits.join(' ');
  } else if (elementEditor && onActivePage(elementEditor)) {
    // Element and document editors replace `editing`, but their row is still the one being edited.
    if (elementEditor.kind === 'element') currentContent = 'element:' + elementEditor.element;
    else if (template) {
      const row = panelTargets.find(target => documentEditorFor(template, target.edits) === elementEditor.editor);
      if (row) currentContent = 'field:' + row.edits.join(' ');
    }
  }
  // Keep the layout picker mounted underneath the selection so returning to the page preserves
  // its previews, scroll position and expanded sections. A hidden inspector uses the canvas controls.
  // Temporary previews must never reparent a live editor; an Inspector pinned in Focus Mode is expanded and hosts it.
  // The native Mac shell hides the page's own inspector (it draws a native one), so editors docked there would be
  // mounted but invisible (#540): inside it they always take their on-canvas presentation.
  const editorDock = !embeddedMode && rightPanel.expanded && !selectedSource ? inspectorHost : null;
  const dock = currentContent ? editorDock : null;
  // The box's own parameters as the model describes them, for the layout the crop was opened in (a layout changed under
  // it ends the crop: the settings are not drawn for another one meanwhile).
  const cropModel = usePanelModel(cropping ? template : undefined, summary?.project, { sheet: cropping?.spread ?? '', ...(cropping?.page ? { page: cropping.page } : {}), owner: { type: 'box', id: cropping?.box ?? '' } });
  const cropFields = cropping && cropModel?.sheet.layout === cropping.layout ? cropModel.sections.find(({ id }) => id === 'box:' + cropping.box) : undefined;
  // Saves a setting of the selected photo's box: the Inspector's when it is docked, else the crop toolbar's.
  function saveCropSetting({ target, param }: FieldNode, value: Values[string]) {
    edit(({ project }) => {
      const state = editableSpread(sheetOfField(project, target), target.page);
      if (!cropping || state?.definition !== cropping.layout || state.boxes[cropping.box]?.photo !== cropPhoto) return;
      writeFieldIn(state, target, value);
    }, param.label + ' updated', undefined, undefined, [{ op: 'set_parameter', ...target, value }]);
  }
  // The box's own settings, and the parameters marked on it besides them.
  const cropOwn = !!cropBox && Object.keys(cropBox.parameters).length > 0;
  const cropMarked = cropping && summary && cropAttached.length > 0
    ? { project: summary.project, spread: sheetById(cropping.spread)!, page: cropping.page, template: templateOf(cropping.spread)!, edits: cropAttached } : undefined;
  const cropSettings = cropping && summary && <>
    {cropOwn && <div className="photo-settings">
      <ModelFields nodes={cropFields?.nodes ?? []} values={cropFields?.values ?? {}} update={saveCropSetting} />
    </div>}
    {cropMarked && <div className="photo-settings">
      <MarkedFields {...cropMarked} edit={(change, notice, operations) => edit((files) => {
        if (editableSpread(sheetIn(files.project, cropping.spread), cropping.page)?.definition === cropping.layout) change(files);
      }, notice, undefined, undefined, operations)} />
    </div>}
  </>;
  // The same as rows of the crop toolbar.
  const cropRows: CropSettingsRow[] | undefined = cropping && !dock ? [
    ...(cropOwn ? [{ id: 'box', nodes: visibleControls(cropFields?.nodes ?? [], cropFields?.values ?? {}), write: saveCropSetting }] : []),
    ...(cropMarked ? [{ id: 'marked', nodes: markedNodes(cropMarked), write: ({ target, param }: FieldNode, value: Values[string]) => edit(({ project }) => {
      if (editableSpread(sheetIn(project, cropping.spread), cropping.page)?.definition === cropping.layout) writeField(project, target, value);
    }, param.label + ' updated', undefined, undefined, [{ op: 'set_parameter', ...target, value }]) }] : []),
  ] : undefined;
  // A compact Inspector shows a rail of its own; a preview of it, the whole Inspector.
  const inspectorCompact = rightPanel.mode === 'compact' && !rightPanel.props['data-preview'];
  const inspectorPanel = useMemo(() => (summary && activeSheet && <Inspector summary={summary} writable={writable}
        coverRatio={coverActive && coverGeometry ? coverGeometry.geometry.sheet.width / coverGeometry.geometry.sheet.height : undefined}
        spread={activeSheet} page={activeSide} source={selectedSource} template={templateOf(activeSheet.id)} render={render ?? lastReady}
        usage={usage} quickLook={quickSource} focus={focusBox}
        targets={panelTargets} currentContent={currentContent}
        open={openInspectorOwner}
        openTarget={openInspectorTarget} place={placeInspector} chooseLayout={chooseInspectorLayout} showSource={showInspectorSource} editCaption={editInspectorCaption} adopt={adoptSource}
        holdPreviews={(!render && !!lastReady) || awaitingFirstRender} targetsStale={targetsStale}
        familyPicker={template && !coverActive && spread && layoutFamily && !awaitingFirstRender && (drawsAxes(template.layoutFamilies?.[layoutFamily], hostWithout)
          ? <FamilyChoice template={template} family={layoutFamily} axes={panelModel?.family?.axes ?? []} current={panelModel?.sheet.layout ?? ''} readOnly={!writable}
            blocked={previewNotice || undefined} chooseLayout={chooseInspectorLayout} />
          // A host without `picker-components` has no frame for a component-only picker: it shows nothing.
          : hostWithout.includes('picker-components') ? null : <HeldPicker
          id={JSON.stringify([summary.handle, spread.id, selectedPage, layoutFamily, summary.templateHash, template.format, summary.network])}>
          {(showing) => <LayoutFamilyPicker
            project={summary.id} template={template} spread={spread} page={selectedPage} chooseLayout={chooseInspectorLayout} params={summary.project.params} family={layoutFamily}
            axes={panelModel?.family?.axes} readOnly={!writable} blocked={previewNotice || undefined} onShowing={showing} />}
        </HeldPicker>)}
        edit={editFromPanel} highlight={setHighlight} select={selectFromPanel} compact={inspectorCompact} />),
    [inspectorCompact, summary, spread, activeSheet, coverActive, selectedSide, selectedPage, sequence, index, writable, selectedSource, template, render, lastReady, usage, focusBox, panelTargets, currentContent, targetsStale, layoutFamily, panelModel, previewNotice, quickSource, openInspectorOwner, openInspectorTarget, placeInspector, chooseInspectorLayout, showInspectorSource, editFromPanel, selectFromPanel, adoptSource, hostWithout]);

  // ── Embedded editor lifecycle ────────────────────────────────────────────────────────────────────────────────
  // The native shell's bridge calls the global registered below. React owns the selection, the active editors and
  // the save queue; the bridge only transports requests and reports their results.
  function notifyEmbeddedWaiters() {
    if (!lifecycleWaiters.current.length) return;
    const remaining: typeof lifecycleWaiters.current = [];
    for (const waiter of [...lifecycleWaiters.current]) {
      let ready = false;
      try { ready = waiter.check(); } catch (error) {
        clearTimeout(waiter.timer);
        waiter.reject(error instanceof Error ? error : new Error(String(error)));
        continue;
      }
      if (ready) {
        clearTimeout(waiter.timer);
        waiter.resolve();
      } else if (lifecycleWaiters.current.includes(waiter)) remaining.push(waiter);
    }
    lifecycleWaiters.current = remaining;
  }
  function waitForEmbedded(check: () => boolean, timeout: number, label: string) {
    if (lifecycleDisposed.current) return Promise.reject(new EmbeddedEditorError('The embedded editor was disposed.', 'disposed', current.current?.id));
    try { if (check()) return Promise.resolve(); } catch (error) {
      return Promise.reject(error instanceof Error ? error : new Error(String(error)));
    }
    return new Promise<void>((resolve, reject) => {
      const waiter = {
        check, resolve, reject,
        timer: setTimeout(() => {
          lifecycleWaiters.current = lifecycleWaiters.current.filter((entry) => entry !== waiter);
          reject(new EmbeddedEditorError('Timed out after ' + timeout + ' ms waiting for ' + label + '.', 'timeout', current.current?.id));
        }, timeout),
      };
      lifecycleWaiters.current.push(waiter);
    });
  }
  function embeddedSelectedSpread() {
    return coverPickedRef.current ? COVER_SPREAD_ID : spreadIdRef.current || null;
  }
  async function drainEmbeddedQueue(awaitReload: boolean) {
    for (;;) {
      const pending = queue.current;
      await pending;
      if (pending === queue.current && pendingTasks.current === 0) break;
    }
    if (awaitReload && reloading.current && !reloadFailed.current) await reloadSettled();
  }
  // Something a finish has to save: an edit still queued, or an open editor with its draft.
  const embeddedUnsaved = () => pendingTasks.current > 0 || !!editing || !!elementEditor || !!cropping
    || Object.values(finishRefs.current).some((ref) => !!ref.current);
  // The host's own finish, which it asks before it closes: with nothing to save it does not wait for a reload, whose
  // template may never load.
  const finishEmbeddedEditingForHost = () => {
    // It asks each time, also long after it refused an edit: only what it has not told the user yet is in its way.
    queueFailures.current = queueFailures.current.filter(({ told }) => !told);
    return finishEmbeddedEditingNow(embeddedUnsaved());
  };
  async function finishEmbeddedEditingNow(awaitReload = true): Promise<CommittedRevision> {
    if (lifecycleDisposed.current) throw new EmbeddedEditorError('The embedded editor was disposed.', 'disposed', current.current?.id);
    if (!current.current) await waitForEmbedded(() => !!current.current, 30000, 'the book to load');
    // An editor held by a running reload cannot save until the reloaded book is on show (a book changed outside).
    if (awaitReload && reloading.current && !reloadFailed.current) {
      await reloadSettled();
      await new Promise<void>((resolve) => setTimeout(resolve, 0));
    }
    const flush: (() => Promise<void>)[] = [];
    for (const ref of [finishRefs.current.element, finishRefs.current.inline, finishRefs.current.popover, finishRefs.current.crop]) {
      if (ref.current) flush.push(ref.current);
    }
    const result = await finishEmbeddedEdits({
      flush,
      drain: async () => {
        await drainEmbeddedQueue(awaitReload);
        await new Promise<void>((resolve) => setTimeout(resolve, 0));
      },
      takeFailures: () => queueFailures.current.splice(0).map(({ message }) => message),
      committed: () => {
        const book = current.current;
        if (!book) throw new EmbeddedEditorError('The editor has no open book.', 'invalid');
        const spread = embeddedSelectedSpread();
        return { revision: book.id, spreadId: spread, sheet: spread === null ? null : embeddedSheetIndex(shownProject(book.project), spread, coverIsSheet(book.project)) ?? null };
      },
    });
    // A crop overlay that was waiting for its re-render to settle still owns `liveSpread`; finish closes it too.
    if (croppingRef.current) setCropping(undefined);
    return result;
  }
  async function syncEmbeddedRevision(revision: string, force: boolean) {
    if (lifecycleDisposed.current) throw new EmbeddedEditorError('The embedded editor was disposed.', 'disposed', current.current?.id);
    if (typeof revision !== 'string' || !revision) throw new EmbeddedEditorError('revision must be a non-empty string.', 'invalid');
    if (!current.current) await waitForEmbedded(() => !!current.current, 30000, 'the book to load');
    const book = current.current;
    if (!book) throw new EmbeddedEditorError('The editor has no open book.', 'invalid');
    if (book.id !== revision && !(!force && api?.hostEdits?.hasShown(revision))) {
      if (!api) throw new EmbeddedEditorError('The editor API is not available.', 'reload-failed', book.id);
      const result = await api.currentProject();
      if ('error' in result) throw new EmbeddedEditorError(result.error, 'reload-failed', current.current?.id);
      if (!force && api.hostEdits?.isBehind(result.value)) return;
      if (result.value.id !== revision) {
        throw new EmbeddedEditorError('The open book is at revision ' + result.value.id + ', not ' + revision + '.', 'reload-failed', current.current?.id ?? result.value.id);
      }
      beginReload();
      adoptReload(result.value);
    } else if (force) {
      // The same revision renders again in a fresh live frame. Its readiness is accepted through the candidate
      // session, which a failed render before this reset (`bookStatus`), so set it before the frame mounts: left
      // unset, the fresh frame's ready report would be dropped and the reload would never settle.
      candidateId.current = revision;
      liveReadyRef.current = undefined;
      setLiveReady(undefined);
      setReload(undefined);
      setReloadEpoch((value) => value + 1);
    }
  }
  // The book as the editor shows it: a format that offers a cover has one, though the saved book may not hold it yet.
  // Read through a ref: the lifecycle's waits outlive the render that started them, and the template arrives with the
  // first render report.
  const embeddedTemplate = useRef(template);
  embeddedTemplate.current = template;
  const shownProject = <P extends ProjectSummary['project']>(project: P) =>
    embeddedTemplate.current ? withDefaultCover(project, embeddedTemplate.current) : project;
  // The cover is a sheet of the book only where its format offers one: a cover kept from another format is not.
  const coverIsSheet = (project: { format?: string }) => !embeddedTemplate.current || Object.keys(coverLayoutsOffered(project, embeddedTemplate.current)).length > 0;
  async function openEmbeddedSpread(spreadId: string, options?: EmbeddedSpreadOptions): Promise<EmbeddedSpreadInfo> {
    if (lifecycleDisposed.current) throw new EmbeddedEditorError('The embedded editor was disposed.', 'disposed', current.current?.id);
    if (typeof spreadId !== 'string' || !spreadId) throw new EmbeddedEditorError('spreadId must be a non-empty string.', 'invalid');
    if (options?.revision !== undefined && (typeof options.revision !== 'string' || !options.revision)) {
      throw new EmbeddedEditorError('revision must be a non-empty string.', 'invalid');
    }
    if (!current.current) await waitForEmbedded(() => !!current.current, 30000, 'the book to load');
    // Flush the open editors before syncing the revision: the reload another revision starts would unmount them
    // with their drafts (`beginReload` clears the canvas editors) and refuse their saves while it runs.
    await finishEmbeddedEditingNow();
    if (options?.revision !== undefined) await syncEmbeddedRevision(options.revision, false);
    // Whether the book has a cover is known once its template is: until the first render reports it, the saved book
    // may not hold the cover it shows.
    if (spreadId === COVER_SPREAD_ID && !embeddedTemplate.current) {
      await waitForEmbedded(() => !!embeddedTemplate.current, 30000, 'the template to load');
    }
    let book = current.current;
    if (!book) throw new EmbeddedEditorError('The editor has no open book.', 'invalid');
    if (embeddedSheetIndex(shownProject(book.project), spreadId, coverIsSheet(book.project)) === undefined) {
      throw new EmbeddedEditorError('Spread ' + JSON.stringify(spreadId) + ' does not exist in the open book.', 'invalid');
    }
    // A book that does not load renders no other sheet: say why instead of waiting for one.
    if (reloadFailed.current && liveReadyRef.current?.spread !== spreadId) {
      throw new EmbeddedEditorError(reloadError.current, 'reload-failed', book.id);
    }
    // An inline editor that just finished keeps `liveSpread` on its spread while it animates away (up to 800 ms):
    // the sheet being opened must not wait that out before its own live frame mounts.
    const leaving = leavingRef.current;
    if (leaving && leaving.spread !== spreadId) {
      setElementEditor((open) => open === leaving ? undefined : open);
      setLeavingEditor(undefined);
    }
    if (spreadId === COVER_SPREAD_ID && !coverGeometryRef.current) {
      await waitForEmbedded(() => coverGeometryRef.current, 30000, 'the cover to be ready');
    }
    selectRef.current(spreadId, false, options?.page);
    await waitForEmbedded(() => {
      const now = current.current;
      if (!now) return false;
      const selected = embeddedSelectedSpread();
      const ready = liveReadyRef.current;
      // Undo may take a new sheet away before it is drawn.
      if (embeddedSheetIndex(shownProject(now.project), spreadId, coverIsSheet(now.project)) === undefined) {
        throw new EmbeddedEditorError('Spread ' + JSON.stringify(spreadId) + ' is no longer in the open book.', 'gone', now.id);
      }
      return selected === spreadId && !!ready && ready.spread === spreadId && ready.project === now.id;
    }, 60000, 'the spread ' + JSON.stringify(spreadId) + ' to become ready');
    book = current.current!;
    return { spreadId, sheet: embeddedSheetIndex(shownProject(book.project), spreadId, coverIsSheet(book.project)) ?? null, revision: book.id, geometry: null };
  }
  async function reloadEmbeddedSpread(revision: string): Promise<EmbeddedSpreadInfo> {
    if (lifecycleDisposed.current) throw new EmbeddedEditorError('The embedded editor was disposed.', 'disposed', current.current?.id);
    if (typeof revision !== 'string' || !revision) throw new EmbeddedEditorError('revision must be a non-empty string.', 'invalid');
    if (!current.current) await waitForEmbedded(() => !!current.current, 30000, 'the book to load');
    await syncEmbeddedRevision(revision, true);
    let book = current.current;
    if (!book) throw new EmbeddedEditorError('The editor has no open book.', 'invalid');
    let target = embeddedSelectedSpread();
    if (!target || embeddedSheetIndex(shownProject(book.project), target, coverIsSheet(book.project)) === undefined) {
      target = embeddedSheetIds(shownProject(book.project), coverIsSheet(book.project))[0] ?? null;
      if (!target) throw new EmbeddedEditorError('The open book has no sheets.', 'reload-failed', book.id);
      if (target === COVER_SPREAD_ID && !coverGeometryRef.current) await waitForEmbedded(() => coverGeometryRef.current, 30000, 'the cover to be ready');
      // The selected sheet is gone, and with it the editors still open on it: they would keep `liveSpread`
      // pinned to a sheet that no longer renders, so the fallback sheet's frame would never become ready.
      setEditing(undefined);
      setElementEditor(undefined);
      setLeavingEditor(undefined);
      setCropping(undefined);
      selectRef.current(target, false);
    }
    // An inline editor still animating away on another sheet also pins the live frame to it; the reload waits for
    // `target` and must not wait that animation out.
    const leaving = leavingRef.current;
    if (leaving && leaving.spread !== target) {
      setElementEditor((open) => open === leaving ? undefined : open);
      setLeavingEditor(undefined);
    }
    const expected = target;
    await waitForEmbedded(() => {
      const now = current.current;
      if (!now) return false;
      const ready = liveReadyRef.current;
      return embeddedSelectedSpread() === expected && !!ready && ready.spread === expected && ready.project === now.id &&
        embeddedSheetIndex(shownProject(now.project), expected, coverIsSheet(now.project)) !== undefined;
    }, 60000, 'revision ' + revision + ' to become ready');
    book = current.current!;
    return { spreadId: expected, sheet: embeddedSheetIndex(shownProject(book.project), expected, coverIsSheet(book.project)) ?? null, revision: book.id, geometry: null };
  }
  // Opens an editor the host names, without a node on the page to click: a document editor of the template, as a
  // dialog, or an element's on the selected sheet. Undefined while the sheet is still updating.
  function showEmbeddedEditor(request: EmbeddedEditorRequest): boolean | undefined {
    const spread = embeddedSelectedSpread();
    // The request comes from the host: only an editor the template itself declares, or an element by its id, and a
    // page that is one of the two.
    const asked: unknown = request;
    if (!spread || typeof asked !== 'object' || asked === null) return false;
    const { editor, element, page: side } = asked as { editor?: unknown; element?: unknown; page?: unknown };
    if ((editor === undefined) === (element === undefined) || (side !== undefined && side !== 'left' && side !== 'right')) return false;
    if (editor !== undefined && (typeof editor !== 'string' || !template?.editors || !Object.hasOwn(template.editors, editor))) return false;
    if (element !== undefined && typeof element !== 'string') return false;
    const page = request.page ?? (sheetById(spread)?.split ? 'left' : undefined);
    if (!sheetInteractive(spread)) return undefined;
    return 'element' in request ? openElementEditor(spread, request.element, page) : showDocumentEditor(request.editor, spread, page, 'dialog');
  }
  const showEmbeddedRef = useRef(showEmbeddedEditor);
  showEmbeddedRef.current = showEmbeddedEditor;
  async function openEmbeddedEditor(request: EmbeddedEditorRequest) {
    // The editor open before this one saves and closes first, as when the host leaves the sheet.
    await finishEmbeddedEditingNow();
    let opened = false;
    await waitForEmbedded(() => {
      const shown = showEmbeddedRef.current(request);
      opened = !!shown;
      return shown !== undefined;
    }, 30000, 'the sheet to be ready');
    return opened;
  }
  async function disposeEmbeddedEditor() {
    if (lifecycleDisposed.current) return;
    lifecycleDisposed.current = true;
    const error = new EmbeddedEditorError('The embedded editor was disposed.', 'disposed', current.current?.id);
    for (const waiter of lifecycleWaiters.current.splice(0)) {
      clearTimeout(waiter.timer);
      waiter.reject(error);
    }
    // The globals hold the one stable wrapper the mount registered, not the actions object of whichever render is
    // current: comparing against that would leave the host with a disposed editor after any re-render.
    const host = window as unknown as Record<string, unknown>;
    if (host[EMBEDDED_EDITOR_GLOBAL] === embeddedGlobalRef.current) delete host[EMBEDDED_EDITOR_GLOBAL];
    if (host.__imageflowEmbeddedEditor === embeddedGlobalRef.current) delete host.__imageflowEmbeddedEditor;
    const apiWindow = window.imageflow as unknown as { embedded?: EmbeddedEditor } | undefined;
    if (apiWindow?.embedded === embeddedGlobalRef.current) delete apiWindow.embedded;
  }
  selectRef.current = select;
  coverGeometryRef.current = !!coverGeometry;
  embeddedActionsRef.current = {
    openSpread: openEmbeddedSpread,
    finishEditing: finishEmbeddedEditingForHost,
    reload: reloadEmbeddedSpread,
    openEditor: openEmbeddedEditor,
    selectPage: (spread, page) => {
      if (embeddedSelectedSpread() !== spread) return false;
      select(spread, false, page);
      return true;
    },
    showFinding: (finding) => { setFound(finding); return true; },
    dispose: disposeEmbeddedEditor,
  };
  useEffect(() => { notifyEmbeddedWaiters(); });
  useEffect(() => {
    if (!embeddedMode) return;
    // A fresh mount (React StrictMode's second mount, or a re-run when the API object changes) owns the lifecycle
    // again: waits rejected by the previous unmount accept callers once more.
    lifecycleDisposed.current = false;
    // One stable object for the whole mount. `embeddedActionsRef.current` is replaced on every render, and the
    // object a first render registered would keep that render's stale closures alive; forwarding through the ref
    // keeps every call on the latest render's state, and gives `dispose()` an identity that survives re-renders.
    const editor: EmbeddedEditor = {
      openSpread: (id, options) => embeddedActionsRef.current!.openSpread(id, options),
      finishEditing: () => embeddedActionsRef.current!.finishEditing(),
      reload: (revision) => embeddedActionsRef.current!.reload(revision),
      openEditor: (request) => embeddedActionsRef.current!.openEditor(request),
      selectPage: (spread, page) => embeddedActionsRef.current!.selectPage(spread, page),
      showFinding: (finding) => embeddedActionsRef.current!.showFinding(finding),
      dispose: () => embeddedActionsRef.current!.dispose(),
    };
    embeddedGlobalRef.current = editor;
    const host = window as unknown as Record<string, unknown>;
    host[EMBEDDED_EDITOR_GLOBAL] = editor;
    host.__imageflowEmbeddedEditor = editor;
    const apiWindow = window.imageflow as unknown as { embedded?: EmbeddedEditor } | undefined;
    if (apiWindow && typeof apiWindow === 'object') apiWindow.embedded = editor;
    window.dispatchEvent(new Event(EMBEDDED_EDITOR_READY_EVENT));
    return () => {
      if (embeddedGlobalRef.current === editor) embeddedGlobalRef.current = null;
      if (host[EMBEDDED_EDITOR_GLOBAL] === editor) delete host[EMBEDDED_EDITOR_GLOBAL];
      if (host.__imageflowEmbeddedEditor === editor) delete host.__imageflowEmbeddedEditor;
      if (apiWindow?.embedded === editor) delete apiWindow.embedded;
      lifecycleDisposed.current = true;
      const error = new EmbeddedEditorError('The embedded editor was disposed.', 'disposed', current.current?.id);
      for (const waiter of lifecycleWaiters.current.splice(0)) {
        clearTimeout(waiter.timer);
        waiter.reject(error);
      }
    };
  }, [embeddedMode, api]);

  const bookSection = panelModel?.sections.find(({ id }) => id === 'document');
  const nativeDocumentTitle = navigator.platform.includes('Mac');
  return <ProjectFilesContext.Provider value={projectFiles}><div className={(nativeDocumentTitle ? 'studio mac-studio' : 'studio') + (busyCursor ? ' is-busy' : '')}>
    <div className="editor-shell">
    <header className="toolbar">
      <div className="toolbar-actions project-context">
        <PanelButton side="left" mode={panelModes.left} shortcut="⌃⌘S" toggle={() => togglePanel('left')} choose={mode => setPanelMode('left', mode)} />
        {!nativeDocumentTitle && <div className="project-identity" title={summary?.folder}
          onContextMenu={(event) => { event.preventDefault(); void api?.documentProxy('path'); }}
          onClick={(event) => { if (event.metaKey) void api?.documentProxy('path'); }}>
          {summary && <button type="button" className="document-proxy" aria-label="Document location" title="⌘-click for location · Drag to Finder"
            draggable onDragStart={(event) => { event.preventDefault(); void api?.documentProxy('drag'); }}
            onClick={(event) => { event.stopPropagation(); void api?.documentProxy('path'); }}><Icon name="book" size={14} /></button>}
          <span className="document-title">{title ?? 'ImageFlow'}</span>
        </div>}
        {summary && <div className="history">
          <button aria-label="Undo" title={undoCommand.label} disabled={!undoCommand.enabled} onClick={() => undo('undo')}><Icon name="undo" /></button>
          <button aria-label="Redo" title={redoCommand.label} disabled={!redoCommand.enabled} onClick={() => undo('redo')}><Icon name="redo" /></button>
        </div>}
        {summary && <div className="canvas-zoom-controls" role="toolbar" aria-label="Book zoom">
          <button type="button" aria-label="Zoom book out" title="Zoom Out (⌘−)" disabled={!(canvasInteractive || agentRendering) || zoom <= .3}
            onClick={() => setZoom((value) => value / 1.2)}><Icon name="minus" /></button>
          <button type="button" className="canvas-zoom-value" aria-label={zoom === 1 ? 'Fit' : 'Return to Fit'}
            aria-description={zoom === 1 ? undefined : Math.round(zoom * 100) + '% of Fit'}
            title={zoom === 1 ? 'Book fits the view' : 'Return to Fit (⌘9) · Hold Space and drag to pan'}
            disabled={zoom === 1} onClick={() => setZoom(1)}>{zoom === 1 ? 'Fit' : Math.round(zoom * 100) + '%'}</button>
          <button type="button" aria-label="Zoom book in" title="Zoom In (⌘+)" disabled={!(canvasInteractive || agentRendering) || zoom >= 3}
            onClick={() => setZoom((value) => value * 1.2)}><Icon name="plus" /></button>
        </div>}
      </div>
      <div className="toolbar-actions">
        <button className="toolbar-icon" aria-label="Presentation" title="Presentation (⇧W)" disabled={!commandState('presentation', menuState).enabled} onClick={() => act('presentation')}><Icon name="play" /></button>
        <div className="export-area">
          {/* One icon in one place: it exports what the book view shows, and cancels while exporting, so the toolbar never
              moves. The stages show in the status bar. The menu beside it exports the other PDF of a book with a cover. */}
          <button className="toolbar-icon export-button" data-exporting={exporting || undefined} disabled={!exporting && !pdfCommand.enabled}
            title={exporting ? 'Cancel export' : pdfLabel + ' (⌘E)'} aria-label={exporting ? 'Exporting, cancel export' : pdfLabel}
            onClick={() => { if (exporting) void api?.cancelExport(); else act('export'); }}>
            {exporting ? <span className="status-spinner" aria-hidden="true" /> : <Icon name="export" />}
          </button>
          {coverGeometry && <ActionMenu className="export-menu" disabled={exporting || !summary || !!busy}
            label={<><Icon name="chevron" /><span className="visually-hidden">Export options</span></>}>
            <button disabled={!contentExportable} onClick={() => act('export', 'content')}>Export Content PDF…</button>
            <button disabled={!coverExportable} onClick={() => act('export', 'cover')}>Export Cover PDF…</button>
          </ActionMenu>}
        </div>
        <button className="toolbar-icon" aria-label="Focus Mode" aria-pressed={focusMode} title="Focus Mode (⌥⌘0)" disabled={!summary} onClick={toggleFocus}><Icon name="workspace" /></button>
        <PanelButton side="bottom" mode={panelModes.bottom} shortcut="⌥⌘3" toggle={() => togglePanel('bottom')} choose={mode => setPanelMode('bottom', mode)} />
        <PanelButton side="right" mode={panelModes.right} shortcut="⌥⌘I" disabled={!summary} toggle={() => togglePanel('right')} choose={mode => setPanelMode('right', mode)} />
      </div>
    </header>
    <div ref={workspace} inert={agentWorking === 'exclusive'} key={projectInstance} className="workspace"
      data-resizing={resizing || panelDragging || undefined} data-focus-mode={focusMode || undefined}
      style={{ '--left-content': panels.left + 'px', '--right-content': panels.right + 'px', '--left-panel': panelSpace(panels, 'left') + 'px', '--right-panel': panelSpace(panels, 'right') + 'px',
        '--bottom-content': panels.bottom + 'px', '--bottom-panel': panelSpace(panels, 'bottom') + 'px', '--bottom-divider': dividerSpace(panels, 'bottom') + 'px',
        '--left-divider': dividerSpace(panels, 'left') + 'px', '--right-divider': dividerSpace(panels, 'right') + 'px' } as CSSProperties}>
      <aside className="project-panel" {...leftPanel.props} aria-label="Sidebar">
        {leftPanel.handle}
        <div inert={!leftPanel.visible} ref={projectContent} className="project-panel-content" style={{ '--settings-height': settingsHeight + 'px' } as CSSProperties}>
        <div className="project-head">
          {summary && <BookTitle title={summary.project.title} fileName={bookName(summary.folder)} writable={settingsWritable}
            rename={(next) => edit(({ project }) => { project.title = next; }, 'Rename book')} />}
          <p className="muted" title={summary?.folder}>{summary && sequence ? sequence.count + ' pages · ' + spreads.length + ' spreads' : '\u00a0'}</p>
        </div>
        {summary && template && <PanelSection id="project.settings" title="Book settings" state={bookSettings} className="document-settings template-controls">
          <fieldset disabled={!settingsWritable}>
            {(Object.keys(template.formats).length > 1 || missingFormat) && <label className="field">Format
              <select value={missingFormat ? summary.project.format : template.formatId} onChange={(event) => {
                changeFormat(event.target.value);
              }}>
                {missingFormat && <option value={summary.project.format} disabled>{summary.project.format} (not in the template)</option>}
                {Object.entries(template.formats).map(([id, label]) => <option key={id} value={id}>{label}</option>)}
              </select></label>}
            <ModelFields nodes={bookSection?.nodes ?? []} values={bookSection?.values ?? {}}
              update={({ target, param }, value) => edit(({ project }) => { writeField(project, target, value); }, param.label + ' updated')} />
          </fieldset>
        </PanelSection>}
        {summary && template && bookSettings[0] && <PanelDivider side="settings" size={settingsHeight} maximum={settingsMaximum} resize={resizeSettings} onResizing={setResizing} />}
        <>
          <SpreadBar state={spreadBarState} run={(command) => runSpread(command, 'bar')} />
          {summary && <div className="thumbs-scroll" onDragOver={reorder.over} onDragLeave={reorder.leave} onDrop={reorder.drop}>
            <div ref={thumbList} className="spread-thumbs artwork-list" data-revision={summary.id}
              role="group" aria-label="Spreads" onKeyDown={thumbKeys}>
              {tileIds.map(id => {
                const i = spreadIndices.get(id) ?? -1;
                const sheet = id === coverInstance ? coverGeometry?.geometry.sheet : undefined;
                const ratio = sheet ? sheet.width / sheet.height : format && format.spreadWidth / format.height;
                const artwork = ratio ? <ArtworkPreview aspectRatio={ratio} src={tilePictures?.get(id)?.src}>
                  {emptiedBox?.spread === id && tilePictures?.get(id)?.revision === emptiedBox.base &&
                    emptiedBox.regions?.map((region, index) => <span key={index} className="thumbnail-empty" aria-hidden="true"
                      style={{ left: region.x * 100 + '%', top: region.y * 100 + '%', width: region.width * 100 + '%', height: region.height * 100 + '%' }} />)}
                  {showPageSelection && id === spread?.id && <>
                    <span className="thumb-page-selection" data-side={selectionSide} aria-hidden="true" />
                    <span className="thumb-facing-page" data-side={selectionSide === 'left' ? 'right' : 'left'} aria-hidden="true" />
                  </>}
                </ArtworkPreview> : null;
                // The cover, the book's first sheet: selected like a spread, but not one of them (no `spread-thumb`), so it is never
                // moved, deleted or counted among them.
                if (id === coverInstance) {
                  const level = spreadIssues.get(id);
                  return <button key={id} data-list-id={id} data-spread={id} data-artwork-revision={tilePictures?.get(id)?.revision} className="cover-thumb" aria-pressed={coverActive} aria-label={coverLabel}
                    title={coverLabel + (level ? ' · ' + (level === 'error' ? 'Has errors' : 'Has warnings') : '')} tabIndex={coverActive ? 0 : -1}
                    onClick={() => select(coverInstance)}>
                    {artwork}
                    <span className="spread-thumb-label">
                      {level && <span className={'issue-dot issue-' + level} />}
                      <span className="pages">Cover</span>
                      <span className="name">{coverDefinition?.label ?? 'Choose a layout'}</span>
                    </span>
                  </button>;
                }
                if (i < 0) return <div key={id} data-spread={id} className="spread-thumb spread-thumb-pending" aria-hidden="true">
                  {artwork}
                  <span className="spread-thumb-label"><span className="name">{pendingLabel(id)}</span></span>
                </div>;
                const displayedLabel = canvasLabels[id] ?? pagesLabel(i) + ' · ' + label(i);
                const [displayedPagesLabel, ...displayedName] = displayedLabel.split(' · ');
                const displayedPages = displayedPagesLabel.replace(/^Pages? /, '');
                const level = spreadIssues.get(id);
                return <button key={id} data-list-id={id} data-spread={id} data-artwork-revision={tilePictures?.get(id)?.revision}
                  aria-pressed={spreadSelected && !coverActive && (awaitingSelection ? id === outlined : selectedSpreads.includes(id))} aria-current={spreadSelected && !coverActive && index === i ? 'page' : undefined} aria-label={displayedLabel}
                  title={displayedLabel + (level ? ' · ' + (level === 'error' ? 'Has errors' : 'Has warnings') : '')}
                  className={'spread-thumb' + (reorder.dragging === id ? ' reordering' : '')} tabIndex={index === i ? 0 : -1}
                  draggable={selectedSpreads.length <= 1 && canReorder && (canMoveSpread(id, i - 1) || canMoveSpread(id, i + 1) || canSwapPagesOf(bookOrder, id))}
                  onDragStart={(event) => reorder.start(event, id, canSwapPagesOf(bookOrder, id) ? thumbPageAt(id, event) : undefined)} onDragEnd={reorder.end}
                  onContextMenu={(event) => { const ids = spreadSelection.context(id, event); void spreadMenu(id, ids); }}
                  onKeyDown={(event) => {
                    if (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10')) { event.preventDefault(); void spreadMenu(id); }
                  }} onClick={(event) => { spreadSelection.choose(id, event); select(id, true, thumbPageAt(id, event)); }}>
                  {artwork}
                  <span className="spread-thumb-label">
                    {level && <span className={'issue-dot issue-' + level} />}
                    <span className="pages">{displayedPages}</span>
                    <span className="name">{canvasLabels[id] ? displayedName.join(' · ') : label(i)}</span>
                  </span>
                </button>;
              })}
              {reorder.indicator?.swap && <div className="thumb-page-swap" aria-hidden="true" style={{
                left: reorder.indicator.rect.x, top: reorder.indicator.rect.y, width: reorder.indicator.rect.width, height: reorder.indicator.rect.height }}>
                <Icon name="swap" /></div>}
              {reorder.indicator && !reorder.indicator.swap && <div className="spread-insertion" aria-hidden="true" style={{ top: reorder.indicator.top }} />}

            </div>
          </div>}
        </>
        </div>
      </aside>
      {leftPanel.expanded ? <PanelDivider side="left" size={panels.left} resize={resizePanel} onResizing={setResizing} modes={leftPanel.divider} /> : <div className="panel-track" />}
      <div className="workspace-center">
        <div ref={canvasWrap} className="canvas-wrap">
          <main ref={canvas} className={'canvas' + (columns ? ' canvas-grid' : '')} aria-label="Book preview" tabIndex={0} aria-busy={updating || undefined} data-zoomed={zoom > 1 || undefined}
            data-pan-ready={canvasGestures.panReady || undefined} data-panning={canvasGestures.panning || undefined} onScroll={() => { rememberViewAnchor(); }}
            onContextMenu={(event) => void canvasMenu(event)} onBlur={(event) => { delete event.currentTarget.dataset.pointerFocus; }} onKeyDown={(event) => {
              delete event.currentTarget.dataset.pointerFocus;
              // The spread commands (its menu, delete) are not the cover's; the arrows step off it.
              if (coverActive) { canvasArrowKeys(event); return; }
              if (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10')) { event.preventDefault(); void spreadMenu(spreadId, [spreadId], selectedSide); } else { spreadDeleteKey(event); canvasArrowKeys(event); }
            }} onPointerDown={(event) => {
              if (!(event.target as HTMLElement).closest('input, textarea, select, button, [contenteditable]')) event.currentTarget.focus({ preventScroll: true });
              event.currentTarget.dataset.pointerFocus = '';
            }}
            onDragOver={(event) => {
              if (!writable || !canvasInteractive || !event.dataTransfer.types.some((type) => type === 'Files' || type === photoMime || type === textMime || type === layoutMime)) return;
              event.preventDefault();
              fileDrop.over(event);
              const { box, setTarget } = locate(event, event.dataTransfer.types);
              setDropTarget(setTarget ? setTargetKey(setTarget) : box ? box.spread + ':' + (box.page ? box.page + ':' : '') + box.id : undefined);
            }} onDragLeave={() => setDropTarget(undefined)} onDrop={drop}>
            {/* An app that makes the edits itself shows its own. */}
            {summary && !spreads.length && !api?.hostEdits && <EmptyBook template={template} writable={writable && !busy} start={start} />}
            {summary && <div ref={stage} className={'stage canvas-grid-stage' + (columns ? ' canvas-multi-col' : '')}
              data-revision={summary.id} data-rendered-revision={renderedRevision} data-ready={canvasReady ? '' : undefined} data-columns={columns || undefined}
              style={{ '--canvas-fit-width': columns ? 'round(down, 100cqw, 1px)' : undefined,
                '--canvas-zoom': zoom, '--canvas-columns': columns || 1,
                '--aspect': format ? format.spreadWidth / format.height : undefined,
                '--cover-width-ratio': coverGeometry && format ? coverGeometry.geometry.sheet.width / format.spreadWidth : 1 } as CSSProperties}
              onClick={(event) => {
                // A click that ended a photo move is not a click.
                if (moved.current) return;
                setFound(undefined);
                const { sheet, side, top, target } = locate(event);
                // A cover without a layout yet has no saved state, and is selected all the same, to choose one.
                if (!sheet || (sheet !== coverInstance && !sheetById(sheet))) return;
                // The native canvas already selected the whole spread and hides page selection.
                // In the standalone editor a click still selects the page before opening its photo.
                const embeddedPhoto = top?.type === 'photo' && document.documentElement.classList.contains('imageflow-live-editor-isolated');
                const current = spreadSelected && activeSheet?.id === sheet &&
                  (embeddedPhoto || coverActive || selectedLayoutMode === 'page' || selectionSide === side);
                select(sheet, false, side);
                // A held editor blocks clicks while the preview is out of date. A click on another field that replays once
                // the held one applied its text (InlineTextEditor) opens that field when the book shows the save: the held
                // editor's context then differs only by its own change.
                const showsCurrent = sheetInteractive(sheet);
                if (!current || (blockedInline && (!showsCurrent || (target && targetKey(target) === editing?.key)))) return;
                if (top) setFocusBox({ box: top.id, at: Date.now() });
                // What is drawn on top decides: a box or element opens its own editor there (see openOwner). A smaller
                // click-to-edit node on top, such as a heading over a photo, opens its popover instead.
                const own = !target || (!!top && target.page === top.page && (target.edits.every((path) =>
                  path.startsWith((top.type === 'element' ? 'elements.' : 'boxes.') + top.id + '.')) ||
                  (target.owner?.id === top.id && (target.owner.type === 'element') === (top.type === 'element'))));
                if (target?.inlineText) openTarget(target);
                else if (top && own) openOwner(top.spread, { type: top.type, id: top.id, page: top.page });
                else if (target && !openDocumentEditor(target, clickAt(event, target))) openEditing({ spread: target.spread, key: targetKey(target) });
              }}
              onDoubleClick={(event) => {
                // Double-clicking a Markdown box shows its text in Quick Look.
                const { top } = locate(event);
                const source = top?.type === 'markdown' && boxSource(top.spread, top.id, top.page);
                if (source) setQuick(source);
              }}
              onPointerDown={(event) => {
                // Pressing an unselected photo may start moving it to another box (the selected one pans instead), and so
                // may pressing a story box that holds its own text, unless an editor is open (its pointer selects text).
                if (event.button !== 0 || !writable || busy) return;
                const { top } = locate(event);
                const state = top && (top.type === 'photo' || top.type === 'markdown') ? scopeSpread(sheetById(top.spread), top.page)?.boxes[top.id] : undefined;
                const kind = top?.type === 'photo' ? 'photo' as const : 'text' as const;
                const source = kind === 'photo' ? state?.photo : !editing && !elementEditor ? state?.text : undefined;
                pendingMove.current = top && source ? { spread: top.spread, box: top.id, page: top.page, kind, source, x: event.clientX, y: event.clientY } : undefined;
              }}
              >
              {(embeddedMode ? tileIds.filter((id) => id === (liveSpread ?? selectedSheetId)) : tileIds).map((id) => {
                const isCover = id === coverInstance;
                const level = spreadIssues.get(id);
                const at = spreadIndices.get(id) ?? -1;
                const displayedLabel = isCover ? coverLabel : canvasLabels[id] ?? (at >= 0 ? pagesLabel(at) + ' · ' + label(at) : pendingLabel(id));
                const sheet = isCover ? coverGeometry?.geometry.sheet : undefined;
                const sheetHeight = sheet ? (!coverDefinition ? Math.min(sheet.height, coverPlaceholderHeight) : sheet.height) : undefined;
                const ratio = sheet && sheetHeight ? sheet.width / sheetHeight : format ? format.spreadWidth / format.height : 1;
                const isSelectedSheet = id === selectedSheetId;
                const isLive = liveSpread === id && (!isCover || !!coverDefinition);
                return <div key={embeddedMode ? 'embedded-live-sheet' : id} data-canvas-spread={id} data-artwork-revision={canvasPictures?.get(id)?.revision}
                  className={'canvas-sheet' + (isCover ? ' canvas-sheet-cover' : '') + (isCover && !coverDefinition ? ' canvas-sheet-cover-unset' : '')}>
                  <div data-canvas-spread={id} className={'sheet-label' + (spreadSelected && id === (coverActive ? coverInstance : outlined) ? ' selected' : '')}>
                    {level && <span className={'issue-dot issue-' + level} />}<span className="sheet-label-name" title={displayedLabel}>{displayedLabel}</span>
                    {spreadSelected && id === outlined && <span className="sheet-layout-mode" data-layout-mode={selectedLayoutMode} aria-label={selectedLayoutMode === 'pages' ? 'Two page layouts' : selectedLayoutMode === 'spread' ? 'Spread layout' : 'Single page'} title={selectedLayoutMode === 'pages' ? 'Two page layouts' : selectedLayoutMode === 'spread' ? 'Spread layout' : 'Single page'}>
                      <Icon name={selectedLayoutMode === 'pages' ? 'pageLayouts' : selectedLayoutMode === 'spread' ? 'spreadLayout' : 'pageLayout'} size={16} activeSide={selectionSide} />
                    </span>}
                  </div>
                  <div className="canvas-sheet-frame" style={{ '--sheet-aspect': ratio } as CSSProperties}>
                    {(!isCover || coverDefinition) && <ArtworkPreview aspectRatio={ratio} src={canvasPictures?.get(id)?.src} />}
                    {isLive && <LiveSheetFrame project={summary.id} spread={id} bookKey={summary.viewKey ?? summary.folder} reloadEpoch={reloadEpoch}
                      busy={busyCursor} hold={holdPreview}
                      inlineEditing={inlineEditing} onInlineEditing={(key) => { if (leavingEditor && key === 'null') leaveEditor(); }}
                      cropPreview={cropPreview} emptied={emptiedBox} accept={acceptCandidate}
                      onNames={tellNames}
                      onReady={(rev, spreadIdReady) => {
                        if (acceptCandidate(rev)) {
                          const entry = { project: rev, spread: spreadIdReady };
                          liveReadyRef.current = entry;
                          setLiveReady((previous) => previous?.project === rev && previous.spread === spreadIdReady ? previous : entry);
                          notifyEmbeddedWaiters();
                        }
                      }}
                      onMetadata={(meta, rev) => {
                        setLiveMetadata((previous) => {
                          const next = new Map(previous);
                          next.set(meta.spread, { revision: rev, meta });
                          return next;
                        });
                        if (rev === summary.id) {
                          const item = sheetById(meta.spread);
                          if (item) shownLayouts.current[meta.spread] = layoutOf(item);
                        }
                      }} />}
                    {!isLive && emptiedBox?.spread === id && canvasPictures?.get(id)?.revision === emptiedBox.base &&
                      emptiedBox.regions?.map((region, idx) => <span key={idx} className="thumbnail-empty" aria-hidden="true"
                        style={{ left: region.x * 100 + '%', top: region.y * 100 + '%', width: region.width * 100 + '%', height: region.height * 100 + '%' }} />)}
                    {isSelectedSheet && !isCover && selectedLayoutMode === 'pages' && selectionSide &&
                      <div data-canvas-spread={id} data-side={selectionSide === 'left' ? 'right' : 'left'} className="facing-page-selection" aria-hidden="true" />}
                    {isSelectedSheet &&
                      <div data-canvas-spread={id} data-layout-mode={selectedLayoutMode} data-side={!isCover && selectedLayoutMode !== 'spread' ? selectionSide : undefined} className="sheet-selection" aria-hidden="true" />}
                    {isSelectedSheet && !isCover && selectedLayoutMode === 'spread' && selectionSide &&
                      <div data-canvas-spread={id} data-page={selectionSide} className="active-spread-page" aria-hidden="true" />}
                    {isCover && coverGeometry && !coverDefinition && <button type="button" className="cover-choose" data-canvas-spread={coverInstance}
                      onClick={(event) => {
                        event.stopPropagation();
                        select(coverInstance, false);
                        if (api?.hostWindow) api.hostWindow.showLayouts(); else showPanel('right');
                      }}>Choose a cover layout</button>}
                    {showGuides && (isCover
                      ? coverGeometry && coverDefinition && <CoverGuides geometry={coverGeometry.geometry} />
                      : format && <Guides spread={id} format={format} />)}
                  </div>
                </div>;
              })}
              <CanvasHover key={hoverEpoch} stage={stage} geometry={geometry} selected={spreadSelected} spread={coverActive ? coverInstance : outlined || spread?.id}
                editKey={editKey} cropping={!!cropping} locate={locate} />
              {activeBox && <div data-canvas-spread={activeBox.spread} className="box-highlight" aria-hidden="true" style={{
                left: activeBox.x, top: activeBox.y, width: activeBox.width, height: activeBox.height,
              }} />}
              {moving?.kind === 'photo' && summary?.photos[moving.source] && <img className="photo-move-ghost" src={summary.photos[moving.source]} alt=""
                style={{ left: moving.x, top: moving.y }} />}
              {moving?.kind === 'text' && summary && <span className="text-move-ghost" style={{ left: moving.x, top: moving.y }}>
                <span className="content-kind" aria-hidden="true">Aa</span>{sourceTitle(summary, 'text', moving.source)}</span>}
              {cropping && cropFrame && cropPhoto && cropSize && summary && <CropEditor key={cropping.spread + ':' + cropping.box + ':' + orientationKey(orientationOf(cropState))}
                box={cropping.box} label={cropBox?.label ?? cropping.box} frame={cropFrame} photo={cropSize} src={orientedSource(photoPreviewUrl(summary, cropPhoto), cropState)}
                turn={turnCropped}
                placement={cropPlacement} settling={!!cropping.settling}
                inchesPerPixel={cropPrint && cropSheet ? cropPrint.width / cropSheet.width / 25.4 : undefined}
                resolution={cropPrint?.resolution} save={saveCrop} close={deselectPhoto} remove={cropPhoto && writable ? removeCroppedPhoto : undefined}
                custom={!!cropFrame.custom} preview={(placement) => setCropPreview(placement && { spread: cropping.spread, box: cropping.box, page: cropping.page, placement })}
                inspectorHost={dock} finishRef={finishRefs.current.crop}
                identity={{ spread: cropping.spread, ...(cropping.page ? { page: cropping.page } : {}), box: cropping.box, attached: cropAttached }}
                openCaption={() => askCaption(cropping.spread, cropping.box, cropping.page)} inspector={<>
                  <PhotoContent summary={summary} spread={scopeSpread(sheetById(cropping.spread), cropping.page)!} box={cropping.box}
                    label={cropBox?.label ?? cropping.box} assigned={deselectPhoto} inspect={source => { deselectPhoto(); choose(source); }} cropping
                    change={(update, notice, operation) => changeSpreadAt(cropping.spread, update, notice, cropping.page, boxOperations(cropping.spread, cropping.page, cropping.box, operation))} />
                  {summary.photoIndex[cropPhoto] && captionPrinted(cropping.layout, cropping.box, cropping.spread, cropping.page) !== false &&
                    <button type="button" className="inspect-caption" aria-label="Edit caption" title={summary.photoIndex[cropPhoto].caption || 'Add caption…'} onClick={() => askCaption(cropping.spread, cropping.box, cropping.page)}>{summary.photoIndex[cropPhoto].caption || 'Add caption…'}</button>}
                  {cropSettings}
                </>}
                toolbarHost={canvasWrap.current}
                // The box's photo and its own parameters (such as Show caption) sit with the selected photo. Replacing or
                // removing the photo ends the selection.
                bar={{
                  summary,
                  photo: cropState && boxPhoto({ summary, spread: scopeSpread(sheetById(cropping.spread), cropping.page)!, box: cropping.box,
                    label: cropBox?.label ?? cropping.box, assigned: deselectPhoto, change: (update, notice, operation) => changeSpreadAt(cropping.spread, update, notice, cropping.page, boxOperations(cropping.spread, cropping.page, cropping.box, operation)) }),
                  turn: turnCropped, settings: cropRows,
                  caption: summary.photoIndex[cropPhoto] ? { photo: cropPhoto, usage,
                    request: captionAsked(cropping.spread, cropping.box, cropping.page), printed: captionPrinted(cropping.layout, cropping.box, cropping.spread, cropping.page),
                    save: (text) => saveCaption({ spread: cropping.spread, box: cropping.box, page: cropping.page, layout: cropping.layout }, cropPhoto, text) } : undefined,
                }} />}
              {editing && inline && summary && textInline && <InlineTextEditor key={editing.session}
                projectId={summary.id} book={summary.viewKey ?? summary.folder} project={summary.project} spread={editSpread ?? { ...inline.spread, definition: '' }} template={editTemplate ?? inline.template} target={inlineTextTarget(inline.target, editTarget)}
                zoom={editSheet?.zoom ?? 1} host={canvasWrap.current} canvasReady={!holdPreview && render?.state !== 'error' && sheetInteractive(editing.spread)} blocked={blockedInline || undefined}
                edit={(change, notice, operations) => edit(change, notice, undefined, undefined, operations)} close={closeEditor} step={stepEditor} shown={setTextShown} notice={setNotice} caption={{ summary, usage }} finishRef={finishRefs.current.inline} />}
              {editing && inline && summary && !textInline && <EditPopover key={editing.session}
                docked={!!dock} compact={!dock && (editing.owner?.type === 'markdown' || embeddedMode && editing.owner?.type !== 'photo')} project={inline.project} spread={inline.spread} page={inline.target.page} template={inline.template} edits={inline.target.edits} host={dock ?? canvasWrap.current}
                finishRef={finishRefs.current.popover}
                textFallback={inline.target.textFallback}
                blocked={blockedInline || undefined}
                edit={editInline} waits={!!api?.hostEdits} close={closeEditor} step={stepEditor} title={editing.owner && ownerLabel(inline.spread, editing.owner)}
                actions={!editing.owner && editPhotoBox && !cropBlocked(editing.spread, editPhotoBox)
                  ? [{ id: 'adjust-crop', label: 'Adjust Crop', run: () => startCrop(editing.spread, editPhotoBox, inline.target.page) }]
                  : editElement && editorOf(editing.spread, editElement)
                    ? [{ id: 'open-editor', label: (editorOf(editing.spread, editElement)!.label ?? 'Open editor') + '…',
                      run: () => openElementEditor(editing.spread, editElement, inline.target.page) }] : undefined}
                source={editing.owner?.type === 'markdown' ? textSource({ summary, spread: scopeSpread(inline.spread, inline.target.page)!, box: editing.owner.id,
                  label: ownerLabel(inline.spread, editing.owner), change: (...change) => changeSpreadInline(editing.owner!.id, ...change), quickLook: setQuick, failure: setError,
                  flow: readyFlow?.[editing.spread + ':' + (inline.target.page ? inline.target.page + ':' : '') + editing.owner.id],
                  importText: () => importFiles({ kind: 'markdown', target: { spread: editing.spread, box: editing.owner!.id, page: inline.target.page } }) }) : undefined}>

                {editing.owner?.type === 'photo' && <PhotoContent summary={summary} spread={scopeSpread(inline.spread, inline.target.page)!} box={editing.owner.id}
                  label={ownerLabel(inline.spread, editing.owner)} change={(...change) => changeSpreadInline(editing.owner!.id, ...change)} inspect={choose} values={!!boxSource(editing.spread, editing.owner.id, inline.target.page)}
                  caption={{ usage, done: closeEditor, autoFocus: captionAsked(editing.spread, editing.owner.id, inline.target.page) !== undefined,
                    printed: captionPrinted(scopeSpread(inline.spread, inline.target.page)?.definition, editing.owner.id, editing.spread, inline.target.page),
                    save: (photo, text) => saveCaption({ spread: inline.spread.id, box: editing.owner!.id, page: inline.target.page,
                      layout: scopeSpread(inline.spread, inline.target.page)?.definition ?? '' }, photo, text) }}
                  adjustCrop={cropBlocked(editing.spread, editing.owner.id, inline.target.page) ? undefined : () => startCrop(editing.spread, editing.owner!.id, inline.target.page)} />}
              </EditPopover>}
            </div>}
            {/* A book that cannot open says why; one that takes long says so below (openingLong). */}
            {!summary && error && <p className="book-loading" role="alert">{error}</p>}
          </main>
          {summary && previewNotice && <div className={geometry ? 'preview-state' : 'preview-message'} role="status">
            {previewNotice}
          </div>}
          {openingLong && <div className="preview-message" role="status">Opening book…</div>}
        </div>
        {/* The panels show from the start, before the book has loaded: what they hold fills in as it arrives. */}
        {bottomPanel.expanded ? <PanelDivider side="bottom" size={panels.bottom} maximum={bottomMaximum} resize={resizePanel} onResizing={setResizing} modes={bottomPanel.divider} /> : <div className="panel-track" />}
        <div className="sources-host" {...bottomPanel.props}>
        {bottomPanel.handle}
        {sourcesPanel || <section className="sources" aria-label="Assets" aria-busy="true"><div className="sources-bar" /></section>}
        </div>
      </div>
      {rightPanel.expanded ? <PanelDivider side="right" size={panels.right} resize={resizePanel} onResizing={setResizing} modes={rightPanel.divider} /> : <div className="panel-track" />}
      <div className="inspector-host" {...rightPanel.props} aria-hidden={!summary || undefined}>
        {rightPanel.handle}
        <div className="selection-inspector" ref={setInspectorHost} />
        {inspectorPanel || <aside className="inspector" aria-label="Inspector" aria-busy={!summary || undefined} />}
      </div>
    </div>
    {summary && template && elementEditor && !editorTargetGone(summary.project, elementEditor) &&
      <ElementEditorDialog inspectorHost={onActivePage(elementEditor) ? editorDock : null} host={canvasWrap.current} key={JSON.stringify(elementEditor)} project={summary.id} book={summary.project} template={templateOf(elementEditor.spread)!}
        presentation={elementEditor.presentation} without={hostWithout} placement={placement} click={elementEditor.click} stage={stage.current} shown={setInlineShown}
        finishRef={finishRefs.current.element}
        spread={sheetById(elementEditor.spread)!} params={summary.project.params} target={elementEditor}
        // A quiet reload (texts, photos or files changed outside the app) leaves the editor usable: its saves wait for the
        // reload (reloadSettled), and a reload that changed its own values shows it as stale.
        blocked={agentWorking === 'exclusive' ? 'Agent is updating the book…' : reloading.current && reloadBlocks ? 'Editing is paused while the book reloads…' : previewError || undefined}
        canvasReady={canvasInteractive} geometry={geometry} edit={(change, notice, operations) => edit(change, notice, undefined, undefined, operations)} close={() => {
          if (elementEditor.presentation === 'inline' && inlineShown) setLeavingEditor(elementEditor);
          else setElementEditor((current) => current === elementEditor ? undefined : current);
        }} importFile={importProjectFile}
          prepare={template?.network?.length ? () => decideNetwork(template, true) : undefined} network={summary.network?.join(' ')} />}
    {summary && quick && <QuickLook view={photoView.value} summary={summary} source={quick} usage={usage} navigate={navigateQuick} list={quickItems}
      close={() => setQuick(undefined)} jump={(id) => select(id)} />}
    {photoView.dialog}
    <SyncConflictHost api={api} />
    <footer className="status-bar">
      <span title={issue || busy || notice || undefined} className={issue ? 'status status-error' : busy || updating || agentActive ? 'status status-busy' : 'status'} role={issue && !summary ? 'alert' : 'status'}>
        {!issue && busy ? <TaskStatus progress={busyTask ?? { text: busy }} cancel={exporting || copying || busyTask?.cancel ? () => void api?.cancelExport() : undefined} />
          : !issue && !agentActive && !notice && updating && reloadStage ? <TaskStatus progress={reloadStage} />
          : !issue && !agentActive && !notice && !updating && loadingPreviews && previewProgress ? <TaskStatus progress={{ text: 'Loading previews from Lightroom', ...previewProgress }} />
          : <>{!issue && (updating || agentActive) && <span className="status-spinner" aria-hidden="true" />}{issue || (agentActive ? agentText : notice || (updating ? updatingText : ''))}</>}
      </span>
      {summary && <SyncStatus api={api} notice={setNotice} />}
      <AgentStatus api={api} />
      {summary && <BookCheckIndicator requestSpread={checkScope} request={checkRequest} check={combinedCheck} checking={!checkCurrent}
        spread={spreadSelected ? activeSheet?.id ?? '' : ''} summary={summary} select={showFinding} pages={findingPages}
        editing={!!(editing || elementEditor || cropping || quick || photoView.dialog)}
        locateFolder={writable && !busy ? () => void runSourceAction({ action: 'locate-folder' }) : undefined} />}
    </footer>
    </div>
    {fileDrop.hint}
  </div></ProjectFilesContext.Provider>;
}
