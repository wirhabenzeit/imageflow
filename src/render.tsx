import { appliesOnReturn, composingKey } from './editor-keys';
import { textAssignments } from './text-assignments';
import type { TextTarget } from './text-assignments';
import { layoutFootprint, shownLayoutStates, planLayoutChange, sheetLayoutLabel } from './layouts';
import type { PresentationView } from './presentation-model';
import { presentationPhotoSource, presentationPicturePixelRatio } from './presentation-model';
import { awaySuggestion, mirrorNote, sourceWarnings, withoutReported } from './away-originals';
import { cachedPreviewText, printProblem, sourceFileName, sourcePath } from './source-locations';
import { renameIds } from './svg-ids';
import { bundlesFamily, familiesOf, missingCharacters, setTemplateFonts } from './fonts';
import { parseSentinel, sentinelStrip, sentinelWidth } from './capture-sentinel';
import type { Sentinel } from './capture-sentinel';
import { measureLayouts, slowLayoutWarnings, stopMeasuringLayouts } from './layout-time';
import { impureMessage, impureSuggestion, installPurityGuards, unlocatedImpureSuggestion } from './purity';
import { activateAllRenderedImages, activateRenderedImageSpreads, configureRenderedImages, pauseRenderedImages, renderedImageNotes, renderedImageState, renderedImagesDrawing, renderingImages, settleRenderedImages, settleRestoredImages, watchRenderedImages } from './rendered-image';
import { measureFacingPage, planFacingPass } from './facing-page';
import type { RenderedImageFailure } from './rendered-image';
import type { ImportMode, SourceReference, SourceStatus } from './source-locations';
import React from 'react';
import * as jsx from 'react/jsx-runtime';
import { flushSync } from 'react-dom';
import { createRoot } from 'react-dom/client';
import { editorURL } from './desktop';
import { bookLayout, maxCanvasIds, maxThumbnailIds } from './desktop';
import { waitForLayoutWidth } from './laid-out';
import type { BookGeometry, BookView, Issue, Rect, RenderStatus, SheetMetadata, TemplateInfo } from './desktop';
import { cssMM, pageLabel, pageSequence, pagesText, resolveFormat, sheetBleed, sheetPages, spanRequiredAt, toMillimeters } from './format';
import { coverSequenceFindings, sequenceFindings } from './sequence-findings';
import { statusPanel } from './check-panel';
import { excerpt } from './source-items';
import { checkReport } from './check-report';
import { templateLocator } from './template-location';
import { printPlan, unavailableMark } from './print-plan';
import type { PrintPlan } from './print-plan';
import { coverLayoutsFor, resolveCover } from './cover';
import type { CoverResolution, ResolvedCover } from './cover';
import { animateReorder, reorderOffsets } from './reorder-motion';
import type { ReorderOffset } from './reorder-motion';
import type { PrintSide, ResolvedFormat } from './format';
import { coverInstance, coverSheet, frameView, scopeSpread, scopeState, sheetIn } from './project';
import { boxDeclaration, expandedBoxes, setCountFindings } from './photo-sets';
import { sheetTemplate } from './cover-sheet';
import type { FixtureMarking, PageSide, RenderProject, SpreadState, Values } from './project';
import { composeHtml, markdownToHtml } from './markdown';
import { textDialect } from './dialects';
import { splitFrontmatter } from './frontmatter';
import { languageHint, languageTag } from './language';
import { isParameterValue, parameterWarnings, resolveParams, resolveValue } from './parameters';
import type { ListItem } from './parameters';
import { fileErrors } from './file-findings';
import type { Parameters } from './parameters';
import { flow } from './text-flow';
import { capabilities, capabilitiesFor } from './runtime-exports';
import { coverPhotoSets, declarationWarnings, loadIssues, placeControlWarnings, removedFeatures, renamedFields } from './declaration-check';
import type { Schema } from './declaration-check';
import { withDefaultCover } from './default-cover';
import { bookIndex, chooseFormat, defaultFormatId, pageTitles, CoverSheet, coverTemplate, currentPhotoRenderFailures, watchPhotoRenderFailures, editorContext, normalizeTemplate, photoNearEvent, refreshedEditorContext, setLivePlacement, withEditorDraft, withEditorGeometry, runtime, setTemplateAssets, setTemplateFiles, SpreadError, SpreadView, templateInfo, templateIssueSchema, templateSchema, unsupportedTemplate, textComposition } from './template';
import type { AnchorLookup, FacingPage, FacingResolution, PhotoRenderFailure, EditorContext, EditorPresentation } from './template';
import type { FlowPosition, Template } from './template';
import { resolveEditPath } from './editing';
import { axisOptions, declaredInTemplate, editorLayoutPreviews, editorLayoutTarget, familyLayouts } from './layouts';
import type { VariantTags } from './layouts';
import { markedEdits, markedNodes, numberOccurrences } from './edit-targets';
import { declaredName, declaredNode, declaredNodes, findDeclared, notDrawnMessage, onPage, ownerOf, ownTarget, pageAttribute, pageOf } from './page-scope';
import { captionKey, captionParameter, textEditorOwner } from './inline-text';
import { inlineTextFrame } from './inline-text-frame';
import { readEdit } from './editing';
import { artworkTarget, parsePreviewRequest, PreviewError } from './preview';
import { countResolution, newResolution, renderedPrint } from './photo-resolution';
import { placementIn } from './spread';
import type { Dimensions } from './spread';
import type { PhotoResolution } from './photo-resolution';
import { previewAspectMismatch, trimAspect } from './template-preview';
import type { PreviewFileReport } from './template-preview';
import type { CoverPreviewMetadata, PreviewMetadata, PagePreviewMetadata, PickerPreviewMetadata } from './preview';
import { Choice } from './choice';
import { inspectionSchema } from './inspection';
import type { ElementInspection, ElementMeasurement } from './inspection';
import { contactSheetLayout, fixtureBannerHeight } from './authoring-artwork';
import { Field, ProjectFilesContext } from './Fields';
import { editorChanges, unknownControl } from './editor-changes';
import { pictureTimeoutMs } from './render-budget';
import { pendingNetwork, pictureFailureSuggestion } from './network-access';
import { coverProofLayout, proofLayout, proofPhotoPixels, proofPixelRatio, proofSheet } from './proof-sheet';
import { isUnavailableSource } from './source-diagnostics';
import './render.css';

const post = (data: unknown) => window.parent.postMessage(data, editorURL.slice(0, -1));
// After the next painted frame. A frame that is not shown yet gets no animation frames, so a short timer stands in.
const afterPaint = () => new Promise<void>((resolve) => {
  const done = () => { clearTimeout(timer); resolve(); };
  const timer = setTimeout(done, 100);
  requestAnimationFrame(() => requestAnimationFrame(done));
});
const isRefit = () => new URLSearchParams(location.search).has('refit');
let resolveRenderReady: ((result: { status: RenderStatus; preview: Window['imageflowPreview'] }) => void) | undefined;
let resolveTemplateReady: ((info: TemplateInfo) => void) | undefined;
function resetRenderReady() {
  window.imageflowRenderStatus = undefined;
  window.imageflowPreview = undefined;
  window.imageflowRenderReady = new Promise((resolve) => { resolveRenderReady = resolve; });
}
function resetTemplateReady() {
  window.imageflowTemplate = undefined;
  window.imageflowTemplateReady = new Promise((resolve) => { resolveTemplateReady = resolve; });
}
function publish(status: RenderStatus) {
  window.imageflowRenderStatus = status;
  (globalThis as { imageflowRenderActivity?: number }).imageflowRenderActivity = Date.now();
  resolveRenderReady?.({ status, preview: window.imageflowPreview });
  resolveRenderReady = undefined;
  if (window.parent !== window) post(status);
}

// A frame of the editor runs in a process of its own, and gets its size from the editor shortly after it starts. Until
// then its document is not laid out: every box measures 0 × 0, and the render would fail with "has no area". While the
// frame is hidden (covered, throttled window on macOS), wait for a non-zero width or visibility instead of timing out
// into a false error (#235); once visible, wait at most 10 s so a genuinely zero-width frame still settles.
function laidOut() {
  return waitForLayoutWidth({
    width: () => document.documentElement.clientWidth,
    hidden: () => document.visibilityState === 'hidden',
    onVisibility: (listener) => {
      document.addEventListener('visibilitychange', listener);
      return () => document.removeEventListener('visibilitychange', listener);
    },
    onResize: (listener) => {
      const observer = typeof ResizeObserver === 'undefined' ? undefined : new ResizeObserver(() => listener());
      observer?.observe(document.documentElement);
      window.addEventListener('resize', listener);
      return () => { observer?.disconnect(); window.removeEventListener('resize', listener); };
    },
  });
}

function loadStyles(url?: string) {
  if (!url) return Promise.resolve();
  return new Promise<void>((resolve, reject) => {
    const link = document.createElement('link');
    link.rel = 'stylesheet';
    link.href = url;
    link.onload = () => resolve();
    link.onerror = () => reject(new Error('The template stylesheet could not be loaded.'));
    document.head.append(link);
  });
}

// Converts a measured CSS pixel distance to millimetres, rounded for reporting.
const reportedMm = (pixels: number, mmPerPixel: number) => Math.round(pixels * mmPerPixel * 10) / 10;
const ptPerMm = 72 / 25.4;

function photoResolutionIssue(node: HTMLElement, minimum: number | undefined, mmPerPixel: number, label: string, source?: string): Issue | undefined {
  const ppi = Number(node.dataset.ppi);
  if (minimum === undefined || !Number.isFinite(ppi) || ppi >= minimum) return;
  const bounds = node.getBoundingClientRect();
  return {
    message: label + ' is ' + Math.round(ppi) + ' ppi (minimum ' + minimum + ').', code: 'photo-resolution-low', source,
    details: { ppi: Math.round(ppi), minimumPpi: minimum,
      boxWidthMm: reportedMm(bounds.width, mmPerPixel), boxHeightMm: reportedMm(bounds.height, mmPerPixel) },
    suggestion: 'Zoom the crop out (set_crop with a smaller zoom), assign a higher-resolution photo, or switch to a layout with a smaller box.',
  };
}

// Whether the rectangles of a box start level below a head that opens it (`alignHeads`); otherwise each flows on its own,
// like chained boxes.
const aligned = (first: HTMLElement) => first.dataset.alignHeads !== undefined;

// A box and the further rectangles it is drawn over, in flow order.
function rectsOf(boxes: Map<string, HTMLElement>, key: string) {
  const rects = [boxes.get(key)!];
  for (let i = 1; boxes.has(key + '#' + i); i++) rects.push(boxes.get(key + '#' + i)!);
  return rects;
}

// Checks a drawn layout instance against its declaration: a spread's, or with the cover template (coverTemplate) the
// cover's, whose findings `location` places on the cover. A standalone capture that discards findings passes
// `diagnostics = false`: the sheet and its boxes are still validated structurally (wrong or duplicate nodes, missing
// boxes and boxes without area still throw), while measurements and checks that only fill warnings and errors are skipped.
function validateSpread(container: HTMLElement, spread: SpreadState, template: Template, format: Pick<ResolvedFormat, 'spreadWidth' | 'resolution'>, where: string,
  warnings: Issue[], errors: Issue[], photos?: { pending: (id: string) => boolean; resolution: PhotoResolution },
  location: Pick<Issue, 'spread' | 'cover' | 'where'> = { spread: spread.id, where }, diagnostics = true) {
  const sheet = container.firstElementChild;
  if (!(sheet instanceof HTMLElement) || !sheet.matches('.if-sheet') || container.childElementCount !== 1) {
    throw new Error('Spread ' + spread.id + ' must render one <Spread> at its root.');
  }
  const definition = template.spreads[spread.definition];
  // The sheet draws the spread's own layout, or one layout per page container (ADR 0009). Each drawn layout must
  // draw each of its boxes exactly once, and nothing it does not declare. A photo set's boxes are the items it shows,
  // the first `max` (src/photo-sets.ts): each is drawn once, and the set's own ID and its items beyond `max` are not.
  const drawnPages = (['left', 'right'] as const).filter((side) => sheet.querySelector('[' + pageAttribute + '="' + side + '"]'));
  if (drawnPages.length && !spread.split) throw new Error(where + ' draws page containers (' + pageAttribute + '), which only ImageFlow draws for a spread shown as pages.');
  const scopes = new Map((drawnPages.length ? drawnPages : [undefined]).map((page) => {
    const id = page ? scopeState(spread, page)?.definition : spread.definition;
    const layout = id !== undefined && Object.hasOwn(template.spreads, id) ? template.spreads[id] : undefined;
    const shown: Pick<Template['spreads'][string], 'boxes' | 'elements' | 'parameters'> | undefined = layout ?? (page && id === undefined ? { boxes: {}, elements: {}, parameters: {} } : undefined);
    if (!shown) throw new SpreadError(where + ' draws the ' + page + ' page without a known layout.', spread.id, { page });
    const expanded = expandedBoxes(shown, scopeState(spread, page));
    return [page, { layout: shown, expanded, boxes: new Set(Object.keys(expanded)), elements: new Set(Object.keys(shown.elements)) }] as const;
  }));
  let diagnoseDeclared: ((found: ReturnType<typeof declaredNodes>[number]) => void) | undefined;
  if (diagnostics) {
    const bounds = sheet.getBoundingClientRect();
    const mmPerPixel = format.spreadWidth / bounds.width;
    const resolution = format.resolution;
    const issue = (message: string, extra: Omit<Issue, 'message' | 'spread' | 'where'> = {}): Issue => ({ message, ...location, ...extra });
    const warn = (messages: string[], extra: Omit<Issue, 'message' | 'spread' | 'where'> = {}) =>
      warnings.push(...messages.map((message) => issue(message, extra)));
    // State the current layout does not show stays with the spread for other layouts; only state that no layout of
    // the template declares is reported.
    const declared = declaredInTemplate(template.spreads);
    const undeclared = (scope: string, parameters: Parameters, values: Values) =>
      Object.fromEntries(Object.entries(values).filter(([id]) => Object.hasOwn(parameters, id) || !declared.param(scope, id)));
    const parameterFix = 'Use set_parameter with an allowed value, or reset_parameter to remove the saved value.';
    for (const [page, { layout: definition }] of scopes) {
      const saved = scopeState(spread, page) ?? { params: {}, boxes: {}, elements: {} };
      warn(parameterWarnings(definition.parameters, undeclared('', definition.parameters, saved.params), 'Layout'),
        { code: 'parameter-invalid', ...onPage(page), suggestion: parameterFix });
      for (const [id, state] of Object.entries(saved.boxes)) {
        // A set item, beyond `max` too, is checked against its set's parameters; one of a set this layout lacks keeps
        // quietly what another layout's set declares.
        const box = boxDeclaration(definition, saved, id, { beyondMax: true });
        const kind = state.photo ? 'photo' : state.text ? 'text' : undefined;
        if (kind && !declared.box(id, kind, saved)) {
          warn(['Content saved for box ' + id + ' fits no box of this template.'], { code: 'content-undeclared', ...onPage(page), box: id,
            source: state.photo ?? state.text, suggestion: 'Declare a ' + (kind === 'photo' ? 'photo' : 'markdown') + ' box ' + id +
              ' in a layout, or discard the saved assignment with clear_box (spread ' + spread.id + ', box ' + id + ').' });
          continue;
        }
        if (box && kind && (kind === 'photo') !== (box.type === 'photo')) continue;
        const parameters = box?.parameters ?? {};
        warn(parameterWarnings(parameters, undeclared('box ' + (declared.set(id, saved) ?? id), parameters, state.params), box?.label ?? 'Box ' + id),
          { code: 'parameter-invalid', ...onPage(page), box: id, suggestion: parameterFix });
      }
      for (const [id, state] of Object.entries(saved.elements)) {
        const element = Object.hasOwn(definition.elements, id) ? definition.elements[id] : undefined;
        if (!element && !declared.element(id)) {
          warn(['Settings saved for element ' + id + ' fit no element of this template.'], { code: 'element-undeclared', ...onPage(page), element: id,
            suggestion: 'Declare element ' + id + ' in a layout, or reset its saved parameters.' });
          continue;
        }
        const parameters = element?.parameters ?? {};
        warn(parameterWarnings(parameters, undeclared('element ' + id, parameters, state.params), element?.label ?? id),
          { code: 'parameter-invalid', ...onPage(page), element: id, suggestion: parameterFix });
      }
    }
    // Templates report problems with their input, such as a file they cannot parse, on the node concerned, with
    // `issue(...)`: a finding carries its own code and location; repeated identical nodes report once. A `data-issue`
    // attribute written by hand is not a finding (removed before 1.0.0) and is reported as a template mistake.
    const reported = new Set<string>();
    for (const node of sheet.querySelectorAll<HTMLElement>('[data-issue]')) {
      if (!node.dataset.issue) continue;
      let finding: Issue;
      let severity: 'error' | 'warning' = 'warning';
      if (node.dataset.issueInfo === undefined) {
        finding = issue('The layout sets a plain data-issue attribute ("' + node.dataset.issue + '"), which ImageFlow no longer reads as a finding.', {
          code: 'template-issue-invalid', ...ownerOf(node),
          suggestion: 'Report it with issue({ code, message }) from imageflow and spread the result onto the node.' });
      } else {
        let info: unknown;
        try { info = JSON.parse(node.dataset.issueInfo); } catch { info = undefined; }
        const parsed = templateIssueSchema.safeParse(info);
        if (!parsed.success) {
          finding = issue('The layout reports an invalid finding: ' + (parsed.error?.issues[0]?.message ?? 'not JSON') + '.', {
            code: 'template-issue-invalid', ...ownerOf(node), suggestion: 'Pass issue() a lowercase code and a message.' });
        } else {
          const { code, message, box, element, parameter, file, details, suggestion } = parsed.data;
          severity = parsed.data.severity;
          const owner = { ...onPage(pageOf(node)), ...(box ? { box } : element ? { element } : ownerOf(node)) };
          finding = issue(message, { code: 'template:' + code, ...owner, ...(parameter ? { parameter } : {}), ...(file ? { source: file } : {}),
            ...(details ? { details } : {}), ...(suggestion ? { suggestion } : {}) });
        }
      }
      const key = severity + JSON.stringify(finding);
      if (reported.has(key)) continue;
      reported.add(key);
      (severity === 'error' ? errors : warnings).push(finding);
    }
    const unknownAt = new Map<PageSide | undefined, Set<string>>();
    for (const node of sheet.querySelectorAll<HTMLElement>('[data-edit]')) {
      const page = pageOf(node);
      // On a sheet shown as pages, a mark outside every drawn page belongs to no layout, so none of its paths resolve.
      const definition = scopes.has(page) ? scopeSpread(spread, page)?.definition ?? '' : undefined;
      const unknown = node.dataset.edit!.split(' ').filter(Boolean).filter((path) => definition === undefined || !resolveEditPath(template, definition, path, undefined, scopeSpread(spread, page)));
      if (unknown.length) unknownAt.set(page, new Set([...unknownAt.get(page) ?? [], ...unknown]));
    }
    for (const [page, unknown] of unknownAt) {
      warn(['The layout marks unknown parameters as editable: ' + [...unknown].join(', ') + '.'], { code: 'edit-path-unknown', ...onPage(page),
        details: { paths: [...unknown].join(' ') }, suggestion: 'Declare these parameters in the layout, or remove them from ctx.edit(...).' });
    }
    diagnoseDeclared = (found) => {
      const { node: box, id, page } = found;
      const { layout, expanded } = scopes.get(page)!;
      const at = onPage(page);
      if (found.kind !== 'element') {
        const assignment = scopeState(spread, page)?.boxes[id];
        // One whose preview is still loading is not missing: its picture comes.
        if (assignment?.photo && box.hasAttribute('data-empty') && !photos?.pending(assignment.photo)) {
          errors.push(issue(expanded[id].label + ' is missing photo ' + assignment.photo + '.', {
            code: 'photo-missing', box: id, ...at, source: assignment.photo, sourceKind: 'photo',
            suggestion: 'Restore the original file, import it again with import_sources, or assign another photo to box ' + id + '.',
          }));
        }
        const finding = photoResolutionIssue(box, resolution?.min, mmPerPixel, expanded[id].label, assignment?.photo);
        if (finding) errors.push(issue(finding.message, { ...finding, box: id, ...at }));
        if (assignment?.photo && photos) countResolution(photos.resolution, box.dataset.ppi === undefined ? undefined : Number(box.dataset.ppi),
          { ...(location.cover ? { cover: true } : { spread: spread.id }), ...at, box: id, source: assignment.photo });
      }
      const rect = box.getBoundingClientRect();
      const overshoot = {
        leftMm: reportedMm(bounds.left - rect.left, mmPerPixel), topMm: reportedMm(bounds.top - rect.top, mmPerPixel),
        rightMm: reportedMm(rect.right - bounds.right, mmPerPixel), bottomMm: reportedMm(rect.bottom - bounds.bottom, mmPerPixel),
      };
      if (rect.left < bounds.left - 1 || rect.top < bounds.top - 1 ||
          rect.right > bounds.right + 1 || rect.bottom > bounds.bottom + 1) {
        const owner = found.kind === 'element' ? { element: id } : { box: id };
        errors.push(issue((expanded[id]?.label ?? layout.elements[id]?.label ?? id) + ' extends outside the bleed.', {
          code: 'outside-bleed', ...owner, ...at,
          details: Object.fromEntries(Object.entries(overshoot).filter(([, value]) => value > 0)),
          suggestion: 'Change the template CSS so this ' + (owner.box ? 'box' : 'element') + ' stays within the sheet, which includes the bleed.',
        }));
      }
    };
  }
  // Boxes by ID, prefixed with their page on a page (`left:hero`), so text flow finds each page's own box.
  const boxes = new Map<string, HTMLElement>();
  for (const found of declaredNodes(sheet)) {
    const { node: box, id, page } = found;
    const scope = scopes.get(page);
    const name = page ? declaredName(found) : id;
    if (!scope) throw new SpreadError(where + ' renders ' + declaredName(found) + ' outside the layouts it draws.', spread.id, { page });
    const { expanded } = scope;
    if (found.kind === 'element') {
      if (!scope.elements.delete(id)) throw new SpreadError(where + ' renders an unknown or duplicate element: ' + name + '.', spread.id, { page });
    } else {
      if (!scope.boxes.delete(id) || expanded[id].type !== found.boxType) {
        throw new SpreadError(where + ' renders an unknown, duplicate, or incompatible box: ' + name + '.', spread.id, { page });
      }
      if (!box.clientWidth || !box.clientHeight) throw new SpreadError(where + ' · ' + name + ' has no area.', spread.id, { page });
      boxes.set(page ? page + ':' + id : id, box);
    }
    diagnoseDeclared?.(found);
  }
  for (const [page, scope] of scopes) {
    if (scope.boxes.size) throw new SpreadError(where + (page ? ' · ' + page + ' page' : '') + ' is missing boxes: ' + [...scope.boxes].join(', ') + '.', spread.id, { page });
  }
  // A Markdown box drawn over several rectangles (`rects`): the first is the box itself, the others are registered as
  // `id#1`, `id#2`, … and flow after it.
  for (const node of sheet.querySelectorAll<HTMLElement>('[data-box-rect]')) {
    const id = node.dataset.boxRect!, page = pageOf(node);
    const key = (page ? page + ':' : '') + id;
    if (!boxes.has(key)) throw new SpreadError(where + ' draws a rectangle of box ' + id + ' without the box itself.', spread.id, { page });
    if (!node.clientWidth || !node.clientHeight) throw new SpreadError(where + ' · rectangle ' + node.dataset.rect + ' of box ' + id + ' has no area.', spread.id, { page });
    boxes.set(key + '#' + node.dataset.rect, node);
  }
  return { sheet, boxes };
}

/**
 * What one layout instance's saved state shows, before it is drawn: file parameters that cannot be read, and its boxes'
 * sources (empty, unavailable, changed in their source). `at` locates the findings on a spread or page, or the cover;
 * `place` names it in suggestions.
 */
function layoutStateFindings(book: RenderProject, definition: Template['spreads'][string], state: Pick<SpreadState, 'params' | 'boxes' | 'elements' | 'sets'>,
  at: Omit<Issue, 'message'>, place: string) {
  const errors: Issue[] = [], warnings: Issue[] = [];
  // The boxes the state shows: a photo set's items count as photo boxes, up to the set's `max`.
  const boxes = expandedBoxes(definition, state);
  const scoped = [
    ...fileErrors(book, definition.parameters, state.params, 'Layout'),
    ...Object.entries(boxes).flatMap(([id, box]) =>
      fileErrors(book, box.parameters, state.boxes[id]?.params ?? {}, box.label).map((finding) => ({ ...finding, box: id }))),
    ...Object.entries(definition.elements).flatMap(([id, element]) =>
      fileErrors(book, element.parameters, state.elements[id]?.params ?? {}, element.label).map((finding) => ({ ...finding, element: id }))),
  ];
  errors.push(...scoped.map((finding) => ({ ...at, ...finding })));
  for (const [box, declaration] of Object.entries(boxes)) {
    const assignment = state.boxes[box];
    const id = declaration.type === 'photo' ? assignment?.photo : assignment?.text;
    const kind = declaration.type === 'photo' ? 'photo' : 'markdown';
    // An empty photo box prints nothing: a full-bleed one, a blank page (beta session of 27 November, page 99).
    if (declaration.type === 'photo' && !id) warnings.push({ ...at, message: 'Photo box ' + declaration.label + ' is empty, so it prints nothing.',
      code: 'photo-box-empty', box, suggestion: 'Place a photo in box ' + box + ' ' + place + ', or choose a layout without it.' });
    const source = id ? book.sources?.[kind + ':' + id] : undefined;
    const unavailable = printProblem(source);
    if (unavailable) errors.push({
      ...at, message: cachedPreviewText(unavailable),
      code: 'source-unavailable', box, source: id || undefined, sourceKind: kind, state: source?.state, problem: unavailable,
      ...(source?.away ? { away: source.away } : {}), suggestion: unavailableSuggestion(source),
    });
    // A text drawn from its copy in the book prints as it is shown: a note where it is placed, never an error (ADR 0015).
    if (source?.away === 'mirror') warnings.push({ ...at, message: (source.problem ?? 'Original unavailable').replace(/\.+$/, '') + '. ' + mirrorNote(source.mirrored),
      code: 'source-mirrored', box, source: id || undefined, sourceKind: kind, state: source.state, problem: source.problem, away: 'mirror',
      ...(source.mirrored ? { details: { mirrored: source.mirrored } } : {}), suggestion: awaySuggestion('mirror') });
    if (source?.reshaped) warnings.push({ ...at, message: 'The photo changed its aspect ratio in its source after it was placed. Check how it is cropped.',
      code: 'source-reshaped', box, source: id || undefined });
    if (source?.outOfDate) warnings.push({ ...at, message: 'The photo is shown as it was before its latest edit in its source. Export prints it as it is now.',
      code: 'source-out-of-date', box, source: id || undefined, suggestion: 'Return to Lightroom’s Library, or choose Refresh from Lightroom Classic in the asset’s menu.' });
  }
  // A photo set is never an empty box: it is checked against its `min` and `max` instead.
  warnings.push(...setCountFindings(definition, state, place).map((finding) => ({ ...at, ...finding })));
  return { errors, warnings };
}

/**
 * The checks of one drawn sheet's text, a spread's or the cover's: fonts that cannot set it, stroked text, size and safe
 * area (`safeAt` gives the safe rectangle at a horizontal position, in mm of the sheet), and text that overflows or
 * overlaps other text. All are warnings.
 */
function sheetTextFindings(sheet: HTMLElement, sheetWidth: number, minimumMm: number | undefined, safeAt: (x: number) => Rect,
  location: Pick<Issue, 'spread' | 'cover' | 'where'>, avoid: readonly Rect[] = []) {
  const warnings: Issue[] = [];
  const at = (message: string): Issue => ({ ...location, message });
  const fontUse = checkFonts(sheet);
  for (const { owner, family, chars } of fontUse.missing) {
    const shown = [...chars].slice(0, 12);
    warnings.push({ ...at('The template’s font ' + family + ' cannot set ' + shown.join(' ') + (chars.size > shown.length ? ' …' : '') +
      '; these characters print in a system font.'), code: 'font-coverage', ...owner,
      details: { family, characters: [...chars].join('') },
      suggestion: 'Bundle a font that contains these characters (its @font-face in the template CSS), or leave them out of the text; fonts.settable() does that for text the template draws.' });
  }
  if (fontUse.stroked) {
    warnings.push({ ...at('Stroked text (“' + fontUse.stroked.text + '”) prints as a Type 3 font, which PDF preflight rejects.'),
      code: 'text-stroked', ...fontUse.stroked.owner,
      suggestion: 'Draw an outline or halo as filled copies of the text shifted around it, or as a shadow, instead of an SVG stroke or -webkit-text-stroke.' });
  }
  warnings.push(...typographyIssues(sheet, sheetWidth, minimumMm, safeAt, location, avoid));
  const round = (value: number) => Math.round(value * 10) / 10;
  const blocks = checkTextBlocks(sheet, sheetWidth);
  for (const { owner: { tag, text, self, ...owner }, clipped, bottomMm, rightMm, clippedBy } of blocks.overflows) {
    const name = describe({ tag, text, self, ...owner });
    const fix = owner.parameter ? 'shorten ' + owner.parameter + ', or ' : '';
    const container = clippedBy ? describe({ ...clippedBy, parameter: undefined }) : undefined;
    warnings.push({ ...at('Text in ' + name + (container ? ' is cut off by its container ' + container + '.' : clipped ? ' is cut off by its box.' : ' runs out of its box.')),
      code: clipped ? 'text-clipped' : 'text-overflows-box', ...owner,
      details: { overflowBottomMm: round(bottomMm), overflowRightMm: round(rightMm), tag, text,
        ...(clippedBy ? { clippedByTag: clippedBy.tag, ...(clippedBy.box ? { clippedByBox: clippedBy.box } : {}),
          ...(clippedBy.element ? { clippedByElement: clippedBy.element } : {}) } : {}) },
      suggestion: 'To fit the text, ' + fix + 'enlarge ' + (container ? 'the clipping ' + clippedBy!.tag + ' container' : 'this ' + tag) +
        ' or reduce the font size or line height in the template.' });
  }
  for (const { owner: { tag, text, self, ...owner }, other, overlapMm } of blocks.overlaps) {
    warnings.push({ ...at('Text in ' + describe({ tag, text, self, ...owner }) + ' overlaps text in ' + describe(other) + '.'),
      code: 'text-overlap', ...owner,
      details: { overlapMm: round(overlapMm), tag, text, otherTag: other.tag, otherText: other.text,
        ...(other.box ? { otherBox: other.box } : {}), ...(other.element ? { otherElement: other.element } : {}),
        ...(other.parameter ? { otherParameter: other.parameter } : {}) },
      suggestion: 'Give each text block its own space in the template layout, limit the length of the parameters they show, ' +
        'or let the first block push the second down instead of positioning both absolutely.' });
  }
  return warnings;
}

function typographyIssues(sheet: HTMLElement, sheetWidth: number, minimum: number | undefined,
  safeAt: (centerX: number) => Rect, location: Pick<Issue, 'spread' | 'cover' | 'where'>, avoid: readonly Rect[] = []) {
  const bounds = sheet.getBoundingClientRect();
  const mmPerPixel = sheetWidth / bounds.width;
  const text = document.createTreeWalker(sheet, NodeFilter.SHOW_TEXT);
  const range = document.createRange();
  // The smallest text below the minimum and the largest safe-area overshoot, each with the box or element it is in.
  let small: { sizeMm: number; owner: ReturnType<typeof ownerOf> } | undefined;
  let outside: { overshootMm: number; owner: ReturnType<typeof ownerOf> } | undefined;
  let nearFold: ReturnType<typeof ownerOf> | undefined;
  for (let node = text.nextNode(); node; node = text.nextNode()) {
    const parent = node.parentElement;
    if (!node.textContent?.trim() || !parent || parent.closest('.if-placeholder, .if-text-placeholder, svg, [data-decorative]')) continue;
    const sizeMm = parseFloat(getComputedStyle(parent).fontSize) * 25.4 / 96;
    if (minimum && sizeMm < minimum && (!small || sizeMm < small.sizeMm)) small = { sizeMm, owner: ownerOf(parent) };
    range.selectNodeContents(node);
    for (const rect of range.getClientRects()) {
      if (!rect.width || !rect.height) continue;
      const x = (rect.left - bounds.left) * mmPerPixel;
      const y = (rect.top - bounds.top) * mmPerPixel;
      const w = rect.width * mmPerPixel;
      const h = rect.height * mmPerPixel;
      const safe = safeAt(x + w / 2);
      const overshootMm = Math.max(safe.x - x, x + w - safe.x - safe.width, safe.y - y, y + h - safe.y - safe.height);
      if (overshootMm > .2 && (!outside || overshootMm > outside.overshootMm)) outside = { overshootMm, owner: ownerOf(parent) };
      if (!nearFold && avoid.some((area) => x < area.x + area.width && x + w > area.x && y < area.y + area.height && y + h > area.y)) {
        nearFold = ownerOf(parent);
      }
    }
  }
  const issues: Issue[] = [];
  if (small && minimum) issues.push({ ...location, message: 'Text is smaller than the format minimum.', code: 'text-too-small', ...small.owner,
    details: { sizePt: Math.round(small.sizeMm * ptPerMm * 10) / 10, minimumPt: Math.round(minimum * ptPerMm * 10) / 10 },
    suggestion: 'Increase the font size in the template CSS or the size parameter of this box or element.' });
  if (outside) issues.push({ ...location, message: 'Text extends outside the safe area.', code: 'text-outside-safe-area', ...outside.owner,
    details: { overshootMm: Math.round(outside.overshootMm * 10) / 10 },
    suggestion: 'Move or inset this text in the template CSS so it stays inside the format safe area.' });
  if (nearFold) issues.push({ ...location, message: 'Some cover text crosses a fold avoidance area.', code: 'cover-text-near-fold', ...nearFold });
  return issues;
}

function printPictures(mode: 'check' | 'preview' | 'export', target = 300) {
  return { mode, pixelRatio: mode === 'check' ? .5 : mode === 'preview' ? 1.5 : target / 96,
    concurrency: mode === 'export' ? 1 : 2, timeoutMs: pictureTimeoutMs[mode] };
}

/**
 * Text the bundled fonts cannot set, and stroked text, per box or element, including text inside SVG such as the
 * labels of a vector map. A character no bundled font has falls back to a system font, and stroked glyphs print as a
 * Type 3 font; PDF preflight rejects both, so the Book check names where they are before export does.
 */
function checkFonts(sheet: HTMLElement) {
  const walker = document.createTreeWalker(sheet, NodeFilter.SHOW_TEXT);
  const missing = new Map<string, { owner: ReturnType<typeof ownerOf>; family: string; chars: Set<string> }>();
  let stroked: { owner: ReturnType<typeof ownerOf>; text: string } | undefined;
  const styles = new Map<Element, CSSStyleDeclaration>();
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const parent = node.parentElement;
    const text = node.textContent ?? '';
    if (!text.trim() || !parent || parent.closest('.if-placeholder, [data-decorative], style, script, title, desc')) continue;
    let style = styles.get(parent);
    if (!style) styles.set(parent, style = getComputedStyle(parent));
    if (style.display === 'none' || style.visibility === 'hidden') continue;
    // The bundled families of the stack set the text, each passing what it lacks to the next; without one, PDF
    // preflight already names the system font.
    const bundled = familiesOf(style.fontFamily).filter(bundlesFamily);
    const family = bundled.join(', ');
    if (bundled.length) {
      const chars = missingCharacters(text, { family: bundled, weight: Number(style.fontWeight) || 400, style: /italic|oblique/.test(style.fontStyle) ? 'italic' : 'normal' });
      if (chars.length) {
        const owner = ownerOf(parent);
        const key = JSON.stringify(owner) + family;
        const entry = missing.get(key) ?? missing.set(key, { owner, family, chars: new Set() }).get(key)!;
        for (const char of chars) entry.chars.add(char);
      }
    }
    const strokeWidth = parseFloat(style.strokeWidth);
    const textStroke = parseFloat(style.getPropertyValue('-webkit-text-stroke-width'));
    if (!stroked && ((parent instanceof SVGElement && style.stroke !== 'none' && strokeWidth > 0) || textStroke > 0)) {
      stroked = { owner: ownerOf(parent), text: text.trim().slice(0, 40) };
    }
  }
  return { missing: [...missing.values()], stroked };
}

// A short description of a text block for findings: its box/element, its edited parameter, its tag and text.
function textOwner(block: HTMLElement) {
  const owner = ownerOf(block);
  const parameter = block.closest<HTMLElement>('[data-edit]')?.dataset.edit;
  const text = (block.textContent ?? '').replace(/\s+/g, ' ').trim();
  const self = declaredNode(block) !== undefined;
  return { ...owner, ...(parameter ? { parameter } : {}), tag: block.localName, self, text: text.length > 60 ? text.slice(0, 59) + '…' : text };
}
const describe = ({ box, element, page, parameter, tag, self }: ReturnType<typeof textOwner>) => {
  const owner = box !== undefined ? declaredName({ kind: 'box', id: box, page }) : element !== undefined ? declaredName({ kind: 'element', id: element, page }) : '';
  if (self && owner) return owner;
  return '<' + tag + '>' + (parameter ? ' showing ' + parameter : '') + (owner ? ' in ' + owner : '');
};

/** Text blocks whose text spills out of their own fixed-size box, or overlaps text in another block. Flowing Markdown
 * boxes report overflow through text flow, and text inside them is not compared with itself. */
function checkTextBlocks(sheet: HTMLElement, sheetWidth: number) {
  const bounds = sheet.getBoundingClientRect();
  const mmPerPixel = sheetWidth / bounds.width;
  const lines = new Map<HTMLElement, DOMRect[]>();
  const walker = document.createTreeWalker(sheet, NodeFilter.SHOW_TEXT);
  const range = document.createRange();
  // Hidden or fully transparent text still has layout rectangles, but nobody sees it overflow or overlap.
  const transparent = new Map<Element, boolean>();
  const invisible = (element: Element): boolean => {
    if (element === sheet) return false;
    let known = transparent.get(element);
    if (known === undefined) {
      known = getComputedStyle(element).opacity === '0' || (!!element.parentElement && invisible(element.parentElement));
      transparent.set(element, known);
    }
    return known;
  };
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    let block = node.parentElement;
    if (!node.textContent?.trim() || !block || block.closest('.if-placeholder, svg, [data-decorative]')) continue;
    if (getComputedStyle(block).visibility !== 'visible' || invisible(block)) continue;
    while (block && block !== sheet && ['inline', 'contents'].includes(getComputedStyle(block).display)) block = block.parentElement;
    if (!block || block === sheet) continue;
    range.selectNodeContents(node);
    const rects = [...range.getClientRects()].filter(({ width, height }) => width > 0.5 && height > 0.5);
    lines.set(block, [...lines.get(block) ?? [], ...rects]);
  }
  const markdown = (block: HTMLElement) => block.closest('[data-box-type="markdown"]');
  // Half a millimetre absorbs sub-pixel rounding when comparing glyph rectangles.
  const tolerance = 0.5 / mmPerPixel;
  const overflows: { block: HTMLElement; owner: ReturnType<typeof textOwner>; clipped: boolean; bottomMm: number; rightMm: number; clippedBy?: ReturnType<typeof textOwner> }[] = [];
  for (const [block, rects] of lines) {
    if (markdown(block) || !rects.length) continue;
    const style = getComputedStyle(block);
    if (style.textOverflow === 'ellipsis') continue;
    // Line-height slack below the last line is not a visible overflow; a quarter line or more means text does not fit.
    const fontSize = parseFloat(style.fontSize), lineHeight = parseFloat(style.lineHeight);
    const threshold = Math.max(tolerance, 0.25 * (Number.isFinite(lineHeight) ? lineHeight : fontSize * 1.2));
    const bottom = block.scrollHeight - block.clientHeight, right = block.scrollWidth - block.clientWidth;
    if (bottom >= threshold || right >= threshold) {
      const clipped = [style.overflowX, style.overflowY].some((value) => value !== 'visible');
      overflows.push({ block, owner: textOwner(block), clipped, bottomMm: Math.max(0, bottom) * mmPerPixel, rightMm: Math.max(0, right) * mmPerPixel });
      continue;
    }
    // A container further out can cut the text off even when the block itself fits its text.
    const text = { top: Math.min(...rects.map(({ top }) => top)), bottom: Math.max(...rects.map(({ bottom }) => bottom)),
      left: Math.min(...rects.map(({ left }) => left)), right: Math.max(...rects.map(({ right }) => right)) };
    for (let ancestor = block.parentElement; ancestor && ancestor !== sheet; ancestor = ancestor.parentElement) {
      const clip = getComputedStyle(ancestor);
      const clipX = clip.overflowX !== 'visible', clipY = clip.overflowY !== 'visible';
      if (!clipX && !clipY) continue;
      const outer = ancestor.getBoundingClientRect();
      const inner = { left: outer.left + ancestor.clientLeft, top: outer.top + ancestor.clientTop };
      const cutBottom = clipY ? Math.max(0, text.bottom - (inner.top + ancestor.clientHeight), inner.top - text.top) : 0;
      const cutRight = clipX ? Math.max(0, text.right - (inner.left + ancestor.clientWidth), inner.left - text.left) : 0;
      if (cutBottom < threshold && cutRight < threshold) continue;
      overflows.push({ block, owner: textOwner(block), clipped: true, bottomMm: cutBottom * mmPerPixel, rightMm: cutRight * mmPerPixel, clippedBy: textOwner(ancestor) });
      break;
    }
  }
  // Text set in paragraphs inside a multi-column container, or inside a node marked with ctx.edit, can fit each
  // paragraph and still overflow the container: extra columns run out sideways. Such a container holds no text of
  // its own, so the loop above never measures it (F-055).
  const containers = new Set<HTMLElement>();
  const visited = new Set<HTMLElement>();
  for (const block of lines.keys()) {
    for (let ancestor = block.parentElement; ancestor && ancestor !== sheet && !visited.has(ancestor); ancestor = ancestor.parentElement) {
      visited.add(ancestor);
      if (lines.has(ancestor) || markdown(ancestor)) continue;
      const style = getComputedStyle(ancestor);
      // Boxes and elements carry data-edit for their own parameters; their artwork may place text outside on purpose.
      const marked = ancestor.hasAttribute('data-edit') && declaredNode(ancestor) === undefined;
      if (marked || style.columnCount !== 'auto' || style.columnWidth !== 'auto') containers.add(ancestor);
    }
  }
  for (const container of containers) {
    if (overflows.some(({ block }) => container.contains(block))) continue;
    const style = getComputedStyle(container);
    if (style.textOverflow === 'ellipsis') continue;
    const fontSize = parseFloat(style.fontSize), lineHeight = parseFloat(style.lineHeight);
    const threshold = Math.max(tolerance, 0.25 * (Number.isFinite(lineHeight) ? lineHeight : fontSize * 1.2));
    const bottom = container.scrollHeight - container.clientHeight, right = container.scrollWidth - container.clientWidth;
    if (bottom < threshold && right < threshold) continue;
    const clipped = [style.overflowX, style.overflowY].some((value) => value !== 'visible');
    overflows.push({ block: container, owner: textOwner(container), clipped, bottomMm: Math.max(0, bottom) * mmPerPixel, rightMm: Math.max(0, right) * mmPerPixel });
  }
  const overlaps: { owner: ReturnType<typeof textOwner>; other: ReturnType<typeof textOwner>; overlapMm: number }[] = [];
  const blocks = [...lines.keys()];
  for (let i = 0; i < blocks.length; i++) {
    for (let j = i + 1; j < blocks.length; j++) {
      const a = blocks[i], b = blocks[j];
      if (a.contains(b) || b.contains(a) || (markdown(a) && markdown(a) === markdown(b))) continue;
      let overlap = 0;
      for (const p of lines.get(a)!) for (const q of lines.get(b)!) {
        const width = Math.min(p.right, q.right) - Math.max(p.left, q.left), height = Math.min(p.bottom, q.bottom) - Math.max(p.top, q.top);
        if (width > tolerance && height > tolerance) overlap = Math.max(overlap, height);
      }
      if (overlap) overlaps.push({ owner: textOwner(a), other: textOwner(b), overlapMm: overlap * mmPerPixel });
    }
  }
  return { overflows: overflows.slice(0, 5).map(({ block: _block, ...overflow }) => overflow), overlaps: overlaps.slice(0, 5) };
}

// True when nothing between the box and its sheet rotates, skews or mirrors it, so its on-screen rectangle is the
// box itself. Crop mode draws the photo over that rectangle. The sheet's own preview scaling is not checked.
function upright(box: HTMLElement, sheet: HTMLElement) {
  for (let node: HTMLElement | null = box; node && node !== sheet; node = node.parentElement) {
    const style = getComputedStyle(node);
    if (style.transform !== 'none') {
      const matrix = new DOMMatrixReadOnly(style.transform);
      if (!matrix.is2D || Math.abs(matrix.b) > 1e-6 || Math.abs(matrix.c) > 1e-6 || matrix.a <= 0 || matrix.d <= 0) return false;
    }
    if (style.rotate && style.rotate !== 'none' && !/^0(deg|rad|grad|turn)?$/.test(style.rotate)) return false;
    if (style.scale && style.scale !== 'none' && style.scale.split(/\s+/).some((value) => parseFloat(value) < 0)) return false;
  }
  return true;
}

// Fits sheets to the frame width and reports where sheets and boxes landed. In book grid mode, each sheet fits
// one column and book order runs left to right, then continues on the next row. The book grows vertically.
type GridRequest = { columns: number };
// The order of a book's spreads as the app has saved it, before this frame's replacement has rendered it: `added` names
// the new spreads, each with the spread it is a copy of (duplicated) or looks like (inserted after it).
export type ProvisionalOrder = { type: 'provisional'; order: string[]; added: Record<string, { like?: string; copy?: boolean }> };
// A sheet laid out by layoutBook: a spread's, or the cover's, which has its own width in mm (`widthMm`).
type LaidSheet = { spread: string; sheet: HTMLElement; widthMm?: number; heightMm?: number };

// Measures one sheet's interactive boxes, edit targets and photo-set drop targets in normalized (0..1) coordinates
// relative to the sheet's own rendered rectangle, so host CSS Grid overlays stay exact at any width or zoom.
function measureSheetMetadata({ spread, sheet, widthMm, heightMm }: LaidSheet, format: ResolvedFormat): SheetMetadata {
  const sheetRect = sheet.getBoundingClientRect();
  const sw = sheetRect.width || 1, sh = sheetRect.height || 1;
  const scale = Number(sheet.style.getPropertyValue('--if-zoom')) || 1;
  const norm = (node: Element): Rect => {
    const r = node.getBoundingClientRect();
    return { x: (r.x - sheetRect.x) / sw, y: (r.y - sheetRect.y) / sh, width: r.width / sw, height: r.height / sh };
  };
  const measure = { spreadWidth: widthMm ?? format.spreadWidth };
  const spreadNode = sheet.querySelector<HTMLElement>('.if-spread');
  const origin = spreadNode ? measuredBounds(spreadNode, sheet, measure) : { x: 0, y: 0, width: measure.spreadWidth, height: heightMm ?? format.height };
  const boxes = declaredNodes(sheet).map(({ node: box, id, page, boxType }) => {
    const rect = box.getBoundingClientRect();
    const measured = measuredBounds(box, sheet, measure);
    const sized = Math.abs(rect.width - box.offsetWidth * scale) < 1.5 && Math.abs(rect.height - box.offsetHeight * scale) < 1.5;
    return {
      spread, id, ...onPage(page), upright: sized && upright(box, sheet),
      rect: { ...measured, x: measured.x - origin.x - (box.closest('.if-page[data-side="right"]') && format.facingPages ? format.trim.width : 0), y: measured.y - origin.y },
      type: (boxType ?? 'element') as BookGeometry['boxes'][number]['type'],
      x: (rect.x - sheetRect.x) / sw, y: (rect.y - sheetRect.y) / sh, width: rect.width / sw, height: rect.height / sh,
      ...(box.dataset.photoRender === 'custom' ? { custom: true } : {}),
    };
  });
  const targets = numberOccurrences([...sheet.querySelectorAll<HTMLElement>(markedNodes)].map((node) => ({
    spread, ...onPage(pageOf(node)), edits: markedEdits(node), ...norm(node), upright: upright(node, sheet),
    ...(node.hasAttribute('data-inline-text') ? { inlineText: true } : {}),
    ...(node.dataset.caption ? { caption: node.dataset.caption, inlineText: true } : {}),
    ...(/^(vertical|sideways)/.test(getComputedStyle(node).writingMode) ? { vertical: true } : {}),
    ...(node.dataset.textFallback ? { textFallback: { parameter: node.dataset.edit!, text: node.dataset.textFallback,
      label: node.dataset.textFallbackLabel ?? 'inherited text' } } : {}),
    ...ownTarget(node),
  })));
  const setTargets = [...sheet.querySelectorAll<HTMLElement>('[data-set-target]')]
    .map((node) => ({ spread, set: node.dataset.setTarget!, ...onPage(pageOf(node)), ...norm(node) }));
  return {
    spread,
    widthMm: widthMm ?? format.spreadWidth,
    heightMm: heightMm ?? format.height,
    boxes,
    targets,
    ...(setTargets.length ? { setTargets } : {}),
  };
}

// `reportGeometry` exposes the laid-out rectangles to the app for a standalone capture (window.imageflowLayoutGeometry).
function layoutBook(root: HTMLElement, initialSheets: LaidSheet[], view: Exclude<BookView, 'sheet'>, format: ResolvedFormat, initial?: GridRequest,
  reportGeometry = window.parent === window && view === 'layouts') {
  let sheets = initialSheets;
  let animations: Animation[] = [];
  // The geometry last reported, from which a provisional order slides the sheets to their new places.
  let reported: BookGeometry | undefined;
  // Until it is replaced, the frame shows a structural edit at once (beta finding: an edit showed nothing until the
  // whole book had rendered again, seconds in a long book). It moves its spreads into the saved order, hides removed
  // ones, and stands in for added ones: a copy of a duplicated spread, an empty sheet of the right size for a new one.
  // What depends on the order inside the pages, such as page numbers and contents, follows with the replacement.
  const provisional = (request: ProvisionalOrder) => {
    const known = new Map(sheets.map((item) => [item.spread, item]));
    const original = new Map(initialSheets.map((item) => [item.spread, item]));
    // The cover is not one of the spreads the order lists: it stays first.
    const next: LaidSheet[] = sheets.filter(({ spread }) => spread === coverInstance);
    for (const spread of request.order) {
      const existing = known.get(spread) ?? original.get(spread);
      if (existing) { next.push(existing); continue; }
      const added = request.added[spread];
      const spreadsOnly = (list: LaidSheet[]) => list.filter((item) => item.spread !== coverInstance);
      const model = (added?.like !== undefined ? known.get(added.like) ?? original.get(added.like) : undefined) ?? spreadsOnly(next).at(-1) ?? spreadsOnly(sheets)[0];
      if (!model) continue;
      const container = document.createElement('div');
      container.className = 'if-spread-container if-provisional';
      container.dataset.spread = spread;
      let sheet: HTMLElement;
      if (added?.copy) {
        sheet = model.sheet.cloneNode(true) as HTMLElement;
        for (const node of sheet.querySelectorAll('[data-edit], [data-box], [data-element], [data-set-target], [data-set]')) {
          node.removeAttribute('data-edit'); node.removeAttribute('data-box'); node.removeAttribute('data-element');
          node.removeAttribute('data-set-target'); node.removeAttribute('data-set');
        }
      } else {
        sheet = document.createElement('div');
        sheet.className = 'if-sheet if-provisional-sheet';
        sheet.style.width = model.sheet.offsetWidth + 'px';
        sheet.style.height = model.sheet.offsetHeight + 'px';
        const paper = model.sheet.querySelector<HTMLElement>('.paper');
        sheet.style.background = (paper && getComputedStyle(paper).backgroundColor) || '#fff';
        sheet.append(Object.assign(document.createElement('div'), { className: 'if-spread' }));
      }
      container.append(sheet);
      next.push({ spread, sheet });
    }
    const wanted = new Set(next.map(({ sheet }) => sheet.parentElement!));
    for (const { sheet } of [...known.values(), ...original.values()]) {
      const container = sheet.parentElement!;
      if (!wanted.has(container)) container.hidden = true;
    }
    // Stand-ins that a newer order no longer lists go.
    for (const container of root.querySelectorAll<HTMLElement>(':scope > .if-provisional')) if (!wanted.has(container)) container.remove();
    for (const { sheet } of next) { const container = sheet.parentElement!; container.hidden = false; root.append(container); }
    const before = reported;
    sheets = next;
    laidOut = '';
    // Measured at rest: a slide still running from an earlier order offsets its sheets by where they came from. A busy
    // frame handles two orders at once, and reported a sheet that slid up where it had been, past the end of the shorter
    // book, so the editor scrolled to blank space below the last spread until the replacement showed.
    animations.forEach((animation) => animation.cancel());
    fit(true);
    const offsets = reorderOffsets(before, reported);
    animations = matchMedia('(prefers-reduced-motion: reduce)').matches ? [] : offsets.flatMap((offset) => {
      const slot = sheets.find((item) => item.spread === offset.spread)?.sheet.parentElement;
      return slot ? [animateReorder(slot, offset)] : [];
    });
  };
  if (view === 'book') {
    window.addEventListener('message', (event: MessageEvent) => {
      if (event.source !== parent || event.origin !== editorURL.slice(0, -1)) return;
      if (event.data?.type === 'prepare-reorder' && Array.isArray(event.data.offsets)) {
        animations.forEach(animation => animation.cancel());
        animations = [];
        if (!matchMedia('(prefers-reduced-motion: reduce)').matches) {
          for (const offset of event.data.offsets as ReorderOffset[]) {
            if (typeof offset.spread !== 'string' || !Number.isFinite(offset.x) || !Number.isFinite(offset.y)) continue;
            const slot = sheets.find(sheet => sheet.spread === offset.spread)?.sheet.parentElement;
            if (!slot) continue;
            const animation = animateReorder(slot, offset);
            animation.pause();
            animation.currentTime = 0;
            animations.push(animation);
          }
        }
        post({ type: 'reorder-ready' });
      } else if (event.data?.type === 'play-reorder' && Number.isFinite(event.data.start)) {
        for (const animation of animations) {
          animation.play();
          animation.startTime = event.data.start - performance.timeOrigin;
        }
      } else if (event.data?.type === 'cancel-reorder') {
        animations.forEach(animation => animation.cancel());
        animations = [];
      } else if (event.data?.type === 'provisional-empty') {
        // A photo box emptied by an edit that is still saving (BookFrame's `emptied`); without a box, shown again.
        for (const node of root.querySelectorAll('[data-provisional-empty]')) node.removeAttribute('data-provisional-empty');
        const { spread, box, page } = event.data;
        if (typeof spread !== 'string' || typeof box !== 'string') return;
        for (const node of sheets.find((sheet) => sheet.spread === spread)?.sheet.querySelectorAll('[data-box-type="photo"][data-box]') ?? []) {
          if (node.getAttribute('data-box') === box && (page === undefined || pageOf(node) === page)) node.setAttribute('data-provisional-empty', '');
        }
      } else if (event.data?.type === 'provisional' && Array.isArray(event.data.order) && event.data.order.every((id: unknown) => typeof id === 'string') &&
          event.data.added && typeof event.data.added === 'object') {
        provisional(event.data as ProvisionalOrder);
      }
    });
  }
  const { pad, gap, columns = 1, columnGap = 0 } = bookLayout[view];
  // How many columns a layout preview spans: a spread's two, as far as there are.
  const unitsOf = (sheet: HTMLElement) => view === 'layouts' ? Math.min(Number(sheet.parentElement?.dataset.layoutUnits) || 1, columns) : 1;
  root.style.setProperty('--if-pad', pad + 'px');
  root.style.setProperty('--if-gap', gap + 'px');
  root.style.setProperty('--if-columns', String(columns));
  root.style.setProperty('--if-column-gap', columnGap + 'px');
  const relative = (node: Element): Rect => {
    const { x, y, width, height } = node.getBoundingClientRect();
    return { x: x + scrollX, y: y + scrollY, width, height };
  };
  let gridColumns = view === 'book' ? initial?.columns ?? 0 : 0;
  let laidOut = '';
  // `moved` reports the geometry as a provisional order (above), so the app slides its labels with the sheets.
  let awaitingRest = false;
  function fit(moved = false) {
    // Sheets a reorder is sliding, or holds where they came from until it starts, are not where they are laid out:
    // measured now, they would be reported at their old places, and stay there for the editor (its labels, outlines and
    // reading position) until the next revision. This layout follows once they are at rest. A provisional order has
    // cancelled its slides before it measures.
    const sliding = moved ? [] : animations.filter((animation) => animation.playState === 'running' || animation.playState === 'paused');
    if (sliding.length) {
      if (!awaitingRest) {
        awaitingRest = true;
        void Promise.allSettled(sliding.map((animation) => animation.finished)).then(() => { awaitingRest = false; laidOut = ''; fit(); });
      }
      return;
    }
    const width = root.clientWidth;
    const size = gridColumns + 'x' + width;
    if (size === laidOut) return;
    laidOut = size;
    root.classList.toggle('if-grid', gridColumns > 0);
    const count = gridColumns || columns;
    root.style.setProperty('--if-columns', String(count));
    const column = (width - pad * 2 - (gridColumns ? gap : columnGap) * (count - 1)) / count;
    for (const { spread, sheet } of sheets) {
      const units = unitsOf(sheet);
      const available = column * units + columnGap * (units - 1);
      // The cover has a row of its own (render.css) and may be much wider than a spread, a jacket with its flaps: it is
      // drawn at the spreads' scale where the row has the room, as in a grid, and else as wide as the row.
      const fitted = spread === coverInstance ? Math.min((width - pad * 2) / sheet.offsetWidth, column / (format.spreadWidth * 96 / 25.4))
        : available / sheet.offsetWidth;
      if (view === 'layouts') sheet.parentElement!.style.gridColumn = 'span ' + units;
      const scale = Math.max(0.01, Math.min(fitted, 1));
      const slot = sheet.parentElement!;
      slot.style.width = sheet.offsetWidth * scale + 'px';
      slot.style.height = sheet.offsetHeight * scale + 'px';
      slot.dataset.fitted = '';
      sheet.style.setProperty('--if-zoom', String(scale));
    }
    const bounds = root.getBoundingClientRect();
    const geometry: BookGeometry = {
      type: 'geometry', width: Math.ceil(bounds.width), height: Math.ceil(bounds.height), ...(gridColumns ? { columns: gridColumns } : {}),
      fitWidth: width,
      sheets: sheets.map(({ spread, sheet }) => ({ spread, ...relative(sheet), zoom: Number(sheet.style.getPropertyValue('--if-zoom')) || 1,
        ...(view === 'layouts' ? { units: unitsOf(sheet) } : {}) })),
      boxes: sheets.flatMap(({ spread, sheet, widthMm }) => {
        const scale = Number(sheet.style.getPropertyValue('--if-zoom')) || 1;
        const measure = { spreadWidth: widthMm ?? format.spreadWidth };
        const origin = measuredBounds(sheet.querySelector<HTMLElement>('.if-spread')!, sheet, measure);
        return declaredNodes(sheet).map(({ node: box, id, page, boxType }) => {
          const rect = relative(box);
          const measured = measuredBounds(box, sheet, measure);
          const sized = Math.abs(rect.width - box.offsetWidth * scale) < 1.5 && Math.abs(rect.height - box.offsetHeight * scale) < 1.5;
          return {
            spread, id, ...onPage(page), upright: sized && upright(box, sheet),
            rect: { ...measured, x: measured.x - origin.x - (box.closest('.if-page[data-side="right"]') && format.facingPages ? format.trim.width : 0), y: measured.y - origin.y },
            type: (boxType ?? 'element') as BookGeometry['boxes'][number]['type'], ...rect,
            ...(box.dataset.photoRender === 'custom' ? { custom: true } : {}),
          };
        });
      }),
      // Nodes that edit the same fields on a sheet, such as a heading shown twice, are told apart by occurrence. Every
      // target names its page, whether or not it is a box or element: two pages' `ctx.edit('heading')` are different
      // targets that edit different saved values. A photo's caption (ctx.Caption) is a target that edits no parameter.
      targets: sheets.flatMap(({ spread, sheet }) => numberOccurrences([...sheet.querySelectorAll<HTMLElement>(markedNodes)].map((node) => ({
        spread, ...onPage(pageOf(node)), edits: markedEdits(node), ...relative(node), upright: upright(node, sheet),
        ...(node.hasAttribute('data-inline-text') ? { inlineText: true } : {}),
        ...(node.dataset.caption ? { caption: node.dataset.caption, inlineText: true } : {}),
        ...(/^(vertical|sideways)/.test(getComputedStyle(node).writingMode) ? { vertical: true } : {}),
        ...(node.dataset.textFallback ? { textFallback: { parameter: node.dataset.edit!, text: node.dataset.textFallback,
          label: node.dataset.textFallbackLabel ?? 'inherited text' } } : {}),
        ...ownTarget(node),
      })))),
    };
    // Where photo sets take dropped photos (PhotoSetTarget): drop targets only, no box to select or crop.
    const setTargets = sheets.flatMap(({ spread, sheet }) => [...sheet.querySelectorAll<HTMLElement>('[data-set-target]')]
      .map((node) => ({ spread, set: node.dataset.setTarget!, ...onPage(pageOf(node)), ...relative(node) })));
    if (setTargets.length) geometry.setTargets = setTargets;
    reported = geometry;
    if (reportGeometry) {
      window.imageflowLayoutGeometry = geometry;
      if (view === 'canvas') window.imageflowSheetMetadata = sheets.map((entry) => measureSheetMetadata(entry, format));
    }
    post(moved ? { ...geometry, motion: performance.timeOrigin + performance.now() } : geometry);
  }
  root.classList.add('if-book', 'if-view-' + view);
  if (view === 'book') {
    // An inline editor is drawn over one element, or one marked node, while it is open; the app asks this frame to
    // hide that occurrence's artwork meanwhile, and to show it again after. Only this preview frame changes.
    let hidden: HTMLElement[] = [];
    window.addEventListener('message', (event: MessageEvent) => {
      if (event.source !== parent || event.origin !== editorURL.slice(0, -1) || event.data?.type !== 'inline-editing') return;
      for (const node of hidden) node.removeAttribute('data-if-editing');
      hidden = [];
      const { spread, element, page, edits, occurrence, key } = event.data;
      // Answered once drawn, so the app shows a frame, or removes an editor, only when the artwork is right.
      void afterPaint().then(() => post({ type: 'inline-editing-applied', key }));
      const sheet = sheets.find((item) => item.spread === spread)?.sheet;
      if (!sheet) return;
      if (typeof element === 'string') {
        hidden = findDeclared(sheet, { element, page: page === 'left' || page === 'right' ? page : undefined }).map(({ node }) => node);
      } else if (typeof edits === 'string') {
        // Occurrences are counted per page, as the geometry numbers them; captions, with no fields, among themselves.
        const marked = [...sheet.querySelectorAll<HTMLElement>(markedNodes)]
          .filter((node) => pageOf(node) === (page === 'left' || page === 'right' ? page : undefined))
          .filter((node) => markedEdits(node).join(' ') === edits)[Number(occurrence) || 0];
        if (marked) hidden = [marked];
      }
      for (const node of hidden) node.setAttribute('data-if-editing', '');
    });
    // While the app crops the photo of a box with a render callback, the template draws the gesture's placement, so
    // its mask or artwork follows the crop before it is saved. Without a placement the saved crop shows again.
    window.addEventListener('message', (event: MessageEvent) => {
      if (event.source !== parent || event.origin !== editorURL.slice(0, -1) || event.data?.type !== 'crop-preview') return;
      const { spread, box, page, placement } = event.data;
      const valid = placement && [placement.centerX, placement.centerY, placement.zoom].every(Number.isFinite);
      if (typeof spread === 'string' && typeof box === 'string' && valid) {
        setLivePlacement(spread, box, { centerX: Math.min(1, Math.max(0, placement.centerX)), centerY: Math.min(1, Math.max(0, placement.centerY)),
          zoom: Math.min(20, Math.max(1, placement.zoom)) }, page === 'left' || page === 'right' ? page : undefined);
      } else setLivePlacement('', '', undefined);
    });
  }
  fit();
  // A standalone panel capture reads geometry once at a fixed width; skip live observers so reused windows never leak them.
  if (reportGeometry) return () => {};
  new ResizeObserver(() => fit()).observe(root);
  // A custom editor consumes actual element sizes, including CSS layout changes within a stable viewport.
  let measuring = false;
  const measure = () => {
    if (measuring) return;
    measuring = true;
    requestAnimationFrame(() => { measuring = false; laidOut = ''; fit(); });
  };
  const elements = new ResizeObserver(measure);
  // Position can change without resizing: a class/style change or a sibling's content may move an element.
  // Observe template content only; fit() writes the surrounding sheet/slot styles, so it cannot retrigger this.
  const layout = new MutationObserver(measure);
  for (const { sheet } of sheets) for (const { node, kind } of declaredNodes(sheet)) if (kind === 'element') elements.observe(node);
  for (const { sheet } of sheets) layout.observe(sheet.querySelector('.if-spread')!, {
    subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['class', 'style', 'hidden', 'open'],
  });
  window.addEventListener('resize', () => fit());
  return (next: GridRequest) => {
    if (view !== 'book') return;
    gridColumns = next.columns;
    fit();
  };
}

type Failure = { message: string; stack?: string; page?: PageSide };
// The message of an error, and the stack of its innermost cause, where template code threw.
function failure(error: unknown): Failure {
  let deepest = error;
  while (deepest instanceof Error && deepest.cause instanceof Error) deepest = deepest.cause;
  const stack = deepest instanceof Error ? deepest.stack : undefined;
  return { ...(error instanceof SpreadError ? onPage(error.page) : {}), message: error instanceof Error ? error.message : String(error), ...(stack ? { stack: stack.slice(0, 4000) } : {}) };
}

class LayoutRenderError extends Error {
  constructor(readonly failures: Map<string, Failure>) {
    super('Layouts failed to render: ' + [...failures].map(([spread, { message }]) => spread + ': ' + message).join('; '));
  }
}

// Problems with the template's own preview image (`preview` in defineTemplate). The app reads the file, since the frame
// cannot; the aspect ratio is compared with the default format's trimmed page, the shape of the New Book tile.
async function templatePreviewWarnings(declared: string, format: Template['format']): Promise<Issue[]> {
  let report: PreviewFileReport;
  try {
    const response = await fetch(location.pathname + '/template-preview?' + new URLSearchParams({ path: declared }));
    if (!response.ok) return [];
    report = await response.json();
  } catch { return []; }
  if ('problem' in report) return [{ message: report.problem, code: 'template-preview-invalid', details: { path: declared },
    suggestion: 'Fix the file or the preview path in the template declaration. Until then the template library shows a render of the opening spread.' }];
  const aspect = trimAspect(format);
  if (!previewAspectMismatch(report.width, report.height, aspect)) return [];
  const ratio = (value: number) => Math.round(value * 100) / 100;
  return [{ message: 'The template preview is ' + report.width + ' × ' + report.height + ' pixels, a ratio of ' + ratio(report.width / report.height) +
    ', but the default format ' + format.label + ' is ' + ratio(aspect) + '. New Book crops the preview to fill its tile.',
  code: 'template-preview-aspect', details: { path: declared, width: report.width, height: report.height, expected: ratio(aspect) },
  suggestion: 'Crop the preview to the default format, such as ' + (aspect >= 1 ? '1200 × ' + Math.round(1200 / aspect) : Math.round(1200 * aspect) + ' × 1200') + ' pixels.' }];
}

// Template declarations that do not satisfy the template contract, by declaration path.
class DeclarationError extends Error {
  constructor(message: string, readonly issues: { path: string; message: string }[]) { super(message); }
}

// Outside the editor, a layout that throws is attributed to its spread; the book still fails as a whole, except that
// a fixture book reports which fixtures failed so the others can be rendered without them.
class LayoutBoundary extends React.Component<{ spread: string; failures: Map<string, Failure>; children: React.ReactNode }, { failed: boolean }> {
  state = { failed: false };
  static getDerivedStateFromError() { return { failed: true }; }
  componentDidCatch(error: unknown) { this.props.failures.set(this.props.spread, failure(error)); }
  render() { return this.state.failed ? null : this.props.children; }
}

// Both PDF pages and artwork captures start from a fully flowed sheet and use the same bleed offsets.
function sheetCrop(format: ResolvedFormat, side: PrintSide, bounds: 'trim' | 'bleed') {
  const { trim, bleed, spreadWidth, height } = format;
  if (side === 'spread') {
    if (bounds === 'bleed') return { x: 0, y: 0, widthMm: spreadWidth, heightMm: height };
    return { x: sheetBleed(format).left, y: bleed.top, widthMm: trim.width * 2, heightMm: trim.height };
  }
  const pages = sheetPages(format);
  const page = pages.find((candidate) => candidate.side === side) ?? pages[0];
  if (bounds === 'bleed') return { x: page.bleedX, y: 0, widthMm: page.bleedWidth, heightMm: height };
  return { x: page.trimX, y: bleed.top, widthMm: trim.width, heightMm: trim.height };
}

// A sheet is copied once per printed side and the original is hidden. SVG references such as clip-path="url(#id)"
// resolve to the first element with that id in the document, which would be the hidden original, so each copy gets
// its own ids and its references follow them.
let printCopies = 0;

// cloneNode copies a canvas element but not its pixels, so a chart drawn on a 2D canvas would print blank.
function copyCanvases(from: HTMLElement, to: HTMLElement) {
  const sources = from.querySelectorAll('canvas'), copies = to.querySelectorAll('canvas');
  sources.forEach((source, i) => {
    const copy = copies[i];
    if (!copy || !source.width || !source.height) return;
    try { copy.getContext('2d')?.drawImage(source, 0, 0); } catch { /* A canvas that cannot be read stays as it is. */ }
  });
}

function croppedSheet(sheet: HTMLElement, crop: ReturnType<typeof sheetCrop>, pixels?: { width: number; height: number }) {
  const page = document.createElement('div');
  page.className = 'if-print-page';
  page.style.width = cssMM(crop.widthMm);
  page.style.height = cssMM(crop.heightMm);
  const clone = sheet.cloneNode(true) as HTMLElement;
  copyCanvases(sheet, clone);
  renameIds(clone, '.p' + ++printCopies);
  let scaleX = 1;
  let scaleY = 1;
  if (pixels) {
    // Lay out the artwork in millimetres, then fit the crop to the integer raster dimensions.
    scaleX = pixels.width / (crop.widthMm * 96 / 25.4);
    scaleY = pixels.height / (crop.heightMm * 96 / 25.4);
    page.classList.add('if-artwork');
    page.style.width = pixels.width + 'px';
    page.style.height = pixels.height + 'px';
    clone.style.transformOrigin = '0 0';
    clone.style.transform = 'scale(' + scaleX + ', ' + scaleY + ')';
    clone.style.top = cssMM(-crop.y * scaleY);
  }
  clone.style.left = cssMM(-crop.x * scaleX);
  page.append(clone);
  return page;
}

// Uses the same flowed sheets and crop geometry as proof/export. Only the current crop and its neighbours
// are mounted at full size; overview crops reuse the final artwork rather than the editor decoration.
async function renderPresentation(root: HTMLElement, sheets: HTMLElement[], spreads: SpreadState[], sequence: ReturnType<typeof pageSequence>, format: ResolvedFormat, start: string,
  replacement: boolean, standalone = false) {
  // Keep source layouts measured while their asynchronous pictures finish. display:none would resize those
  // pictures to zero and cancel them; the presentation copies receive their finished pixels below.
  const sourceWidth = root.getBoundingClientRect().width;
  Object.assign(root.style, { position: 'absolute', left: '-100000px', top: '0', width: sourceWidth + 'px', visibility: 'hidden', pointerEvents: 'none' });
  root.inert = true;
  root.setAttribute('aria-hidden', 'true');
  const stage = document.createElement('div');
  stage.className = 'if-presentation';
  document.body.append(stage);
  const initial = Math.max(0, spreads.findIndex(({ id }) => id === start));
  let state: PresentationView = { spread: spreads[initial]?.id ?? '', side: hasSinglePage(format) ? 'page' : sequence.spreads[initial]?.span ?? 'spread', bounds: 'trim', overview: false };
  const cache = new Map<string, HTMLElement>();
  const sources = new Map<HTMLElement, HTMLElement>();
  const frameBounds = new Map<HTMLElement, { top: number; bottom: number }>();
  // The drawn <svg> each presentation copy of a vector picture shows, so a copy is replaced only when it changes.
  const copiedVectors = new WeakMap<HTMLElement, Element | null>();
  let warm = false;
  let drawRevision = 0;
  let lastWidth = 0;
  let overviewViewport: { top: number; bottom: number } | undefined;
  const overviewMargin = 600;
  function loadFramePhotos(frame: HTMLElement) {
    for (const image of frame.querySelectorAll<HTMLImageElement>('img[data-src]')) {
      if (image.getAttribute('src')) continue;
      image.loading = state.overview ? 'lazy' : 'eager';
      image.src = presentationPhotoSource(image.dataset.src!, image.getBoundingClientRect().width * (devicePixelRatio || 1), state.overview);
    }
  }
  function loadVisibleOverviewPhotos() {
    if (!state.overview || !standalone) return;
    const top = (overviewViewport?.top ?? 0) - overviewMargin;
    const bottom = (overviewViewport?.bottom ?? Math.min(innerHeight, 1200)) + overviewMargin;
    for (const [frame, bounds] of frameBounds) {
      if (bounds.bottom >= top && bounds.top <= bottom) loadFramePhotos(frame);
    }
  }
  let firstPaint!: () => void;
  const painted = new Promise<void>((resolve) => { firstPaint = resolve; });
  // A new revision's frame (`replacement`) starts at the spread the presentation started on, and is told the spread on
  // screen once it has drawn. It is ready only with that spread's photos, so it does not load them after it replaced
  // the previous frame, when they blinked. The presentation's first frame starts on the spread on screen, and an empty
  // book is never told a spread: neither waits.
  let told = !replacement || !spreads.length;
  const untold = told ? undefined : setTimeout(() => { told = true; draw(); }, 2000);
  function syncPictures() {
    for (const [frame, sheet] of sources) {
      const originals = sheet.querySelectorAll<HTMLElement>('.if-rendered-image');
      frame.querySelectorAll<HTMLElement>('.if-rendered-image').forEach((picture, i) => {
        const original = originals[i];
        if (!original) return;
        picture.dataset.rendered = original.dataset.rendered;
        picture.title = original.title;
        for (const property of ['--if-failure-line', '--if-failure-lines']) picture.style.setProperty(property, original.style.getPropertyValue(property));
        const image = picture.querySelector<HTMLElement>(':scope > img') as HTMLImageElement | null;
        const source = original.querySelector<HTMLElement>(':scope > img') as HTMLImageElement | null;
        if (image && source?.getAttribute('src') && image.getAttribute('src') !== source.getAttribute('src')) image.src = source.src;
        if (image && source) image.style.display = source.style.display;
        // A vector picture is an <svg> element, not an image source: copy the drawing itself. A copy made before the
        // picture was drawn, or restored from the cache, would otherwise never show it, such as a map's borders and
        // labels over its shaded relief.
        const vector = picture.querySelector<HTMLElement>(':scope > div'), drawn = original.querySelector<HTMLElement>(':scope > div');
        if (!vector || !drawn) return;
        const svg = drawn.firstElementChild;
        if (copiedVectors.get(vector) !== svg) {
          copiedVectors.set(vector, svg);
          if (svg) {
            const copy = svg.cloneNode(true) as Element;
            renameIds(copy, '.p' + ++printCopies);
            vector.replaceChildren(copy);
          } else vector.replaceChildren();
        }
        vector.style.display = drawn.style.display;
        if ('vector' in original.dataset) picture.dataset.vector = ''; else delete picture.dataset.vector;
      });
    }
  }
  function draw() {
    const revision = ++drawRevision;
    const width = innerWidth, height = innerHeight;
    lastWidth = width;
    const at = Math.max(0, spreads.findIndex(({ id }) => id === state.spread));
    const visible = state.overview ? spreads.map((_, i) => i) : (warm ? [at, at - 1, at + 1] : [at]).filter((i) => i >= 0 && i < sheets.length);
    // In a standalone presentation without the editor's picture cache, opening the overview grid must not kick off
    // WebGL/canvas draws for every map in the book at once.
    activateRenderedImageSpreads(state.overview && standalone ? (spreads[at] ? [spreads[at].id] : []) : visible.map((i) => spreads[i].id));
    const columns = Math.max(1, Math.floor(width / 240));
    const cellWidth = width / columns, cellHeight = 200;
    const overviewTop = state.overview && typeof state.overviewTop === 'number' && Number.isFinite(state.overviewTop)
      ? Math.max(0, state.overviewTop) : 0;
    const keep = new Set<string>();
    const fresh: HTMLElement[] = [];
    stage.classList.toggle('overview', state.overview);
    const rects: BookGeometry['sheets'] = [];
    visible.forEach((i, n) => {
      const side = state.overview || i !== at ? (hasSinglePage(format) ? 'page' : sequence.spreads[i].span) : state.side;
      const crop = sheetCrop(format, side, state.bounds);
      const scale = Math.min(((state.overview ? cellWidth : width) - 32) / crop.widthMm, ((state.overview ? cellHeight : height) - 32) / crop.heightMm);
      const w = Math.max(1, crop.widthMm * scale), h = Math.max(1, crop.heightMm * scale);
      const key = [i, side, state.bounds, w, h, state.overview].join(':');
      keep.add(key);
      let frame = cache.get(key);
      if (!frame) {
        frame = croppedSheet(sheets[i], crop, { width: w, height: h });
        frame.classList.add('if-present-crop');
        cache.set(key, frame);
        sources.set(frame, sheets[i]);
        stage.append(frame);
        fresh.push(frame);
      }
      const x = state.overview ? (n % columns) * cellWidth + (cellWidth - w) / 2 : (width - w) / 2;
      const y = state.overview ? overviewTop + Math.floor(n / columns) * cellHeight + (cellHeight - h) / 2 : (height - h) / 2;
      frameBounds.set(frame, { top: y, bottom: y + h });
      Object.assign(frame.style, { position: 'absolute', left: x + 'px', top: y + 'px', visibility: !state.overview && i !== at ? 'hidden' : 'visible',
        outline: state.overview && i === at ? '2px solid #87baff' : '' });
      if (state.overview || i === at) rects.push({ spread: spreads[i].id, x, y, width: w, height: h });
    });
    for (const [key, frame] of cache) if (!keep.has(key)) {
      for (const image of frame.querySelectorAll('img')) image.removeAttribute('src');
      frame.remove(); sources.delete(frame); frameBounds.delete(frame); cache.delete(key);
    }
    // In a standalone overview the iframe spans the full grid height so the parent scrolls natively on iOS Safari;
    // load only tiles near the parent's scroll viewport so large books don't decode every thumbnail at once.
    if (state.overview && standalone) loadVisibleOverviewPhotos();
    else for (const frame of fresh) loadFramePhotos(frame);
    syncPictures();
    post({ type: 'geometry', width, height: state.overview ? overviewTop + Math.ceil(spreads.length / columns) * cellHeight : height,
      overview: state.overview, sheets: rects, boxes: [], targets: [] });
    if (!warm) {
      const images = [...stage.querySelectorAll<HTMLImageElement>('img[data-src]')];
      void Promise.all(images.map((image) => image.complete ? Promise.resolve() : new Promise<void>((resolve) => {
        const loaded = () => { image.removeEventListener('load', loaded); image.removeEventListener('error', loaded); resolve(); };
        image.addEventListener('load', loaded, { once: true }); image.addEventListener('error', loaded, { once: true });
      }))).then(() => {
        // Then decoded: the crop shows full originals, and one that has only loaded is drawn as empty paper until
        // Chromium has decoded it, so the photos blinked once the frame replaced the previous one. The candidate frame
        // is painted (opacity .01, not hidden), so decode() resolves; a short cap guards against one that does not.
        // Readiness also follows the latest crop if fullscreen resized it meanwhile.
        const shown = [...stage.querySelectorAll<HTMLImageElement>('img')].filter((image) => image.getAttribute('src') && image.closest<HTMLElement>('.if-present-crop')?.style.visibility !== 'hidden');
        return Promise.race([Promise.allSettled(shown.map((image) => image.decode())), new Promise((resolve) => setTimeout(resolve, 3000))]);
      }).then(() => {
        if (revision === drawRevision && told) firstPaint();
      });
    }
  }
  window.addEventListener('message', (event) => {
    if (event.source !== parent || event.origin !== editorURL.slice(0, -1)) return;
    if (event.data?.type === 'present-viewport' && typeof event.data.top === 'number' && typeof event.data.bottom === 'number') {
      overviewViewport = { top: event.data.top, bottom: event.data.bottom };
      loadVisibleOverviewPhotos();
      return;
    }
    if (event.data?.type === 'present-zoom') {
      // The presentation's pinch zoom, applied here so this frame draws all of the artwork it shows (Presentation.tsx).
      const zoom = event.data.zoom as { x: number; y: number; scale: number } | null;
      const valid = zoom && [zoom.x, zoom.y, zoom.scale].every(Number.isFinite) && zoom.scale > 0;
      stage.style.transformOrigin = '0 0';
      stage.style.transform = valid ? 'translate(' + zoom.x + 'px, ' + zoom.y + 'px) scale(' + zoom.scale + ')' : '';
      return;
    }
    if (event.data?.type !== 'present') return;
    const next = event.data as PresentationView;
    const valid = spreads.some(({ id }) => id === next.spread) && ['page', 'left', 'right', 'spread'].includes(next.side) && ['trim', 'bleed'].includes(next.bounds);
    // A spread this revision removed keeps the one the frame shows, without waiting to be told another.
    if (!valid && told) return;
    if (valid) {
      if (!next.overview) overviewViewport = undefined;
      state = next;
    }
    told = true;
    clearTimeout(untold);
    draw();
  });
  window.addEventListener('resize', () => {
    // In overview the parent resizes this iframe to fit the grid's height; tile layout depends only on width.
    if (state.overview && innerWidth === lastWidth) return;
    draw();
  });
  window.addEventListener('keydown', (event) => {
    if (event.metaKey || event.ctrlKey) return;
    event.preventDefault();
    post({ type: 'present-key', key: event.key, shiftKey: event.shiftKey, metaKey: event.metaKey, ctrlKey: event.ctrlKey, altKey: event.altKey });
  });
  let queued: ReturnType<typeof setTimeout> | undefined;
  watchRenderedImages(() => { queued ??= setTimeout(() => { queued = undefined; syncPictures(); }, 0); });
  draw();
  // The current spread gets the first photo requests. Neighbours warm only after it can be shown, and slow
  // generated artwork fills in progressively instead of holding the entire presentation behind it.
  await painted;
  warm = true;
  setTimeout(draw, 0);
}
const hasSinglePage = (format: ResolvedFormat) => !format.facingPages;

function makePrintPages(root: HTMLElement, sheets: HTMLElement[], sequence: ReturnType<typeof pageSequence>, format: ResolvedFormat) {
  const style = document.createElement('style');
  const { outputWidth, height } = format;
  style.textContent = '@page { size: ' + cssMM(outputWidth) + ' ' + cssMM(height) + '; margin: 0; }';
  document.head.append(style);
  const pages = document.createDocumentFragment();
  for (const [index, sheet] of sheets.entries()) {
    for (const side of sequence.spreads[index].sides) {
      pages.append(croppedSheet(sheet, sheetCrop(format, side, 'bleed')));
    }
  }
  root.hidden = true;
  document.body.append(pages);
}

// The design proof (proof-sheet): each spread once, cropped to its trim and scaled alike, `perPage` to an A4 sheet,
// with its pages, layout and problems under it.
type ProofOptions = { perPage: number; title: string; date: string };
function proofUnit(format: ResolvedFormat, span: string): PrintSide {
  return !format.facingPages ? 'page' : span === 'left' || span === 'right' ? span : 'spread';
}
function proofLayoutFor(format: ResolvedFormat, perPage: number) {
  const unit = { width: format.trim.width * (format.facingPages ? 2 : 1), height: format.trim.height };
  return { unit, layout: proofLayout(unit, perPage) };
}
/** Marks the printed pages whose originals could not be read. The mark is a picture without transparency: it brings the
 *  PDF no font and nothing a print format may forbid. */
async function markUnavailable(plan: PrintPlan, surface?: 'cover') {
  if (!plan.pages.some((page) => page.unavailable)) return;
  const scale = 4, height = 22;
  const mark = document.createElement('canvas');
  const draw = mark.getContext('2d')!;
  const font = 8 * scale + 'px Helvetica, Arial, sans-serif';
  draw.font = font;
  mark.width = Math.ceil(draw.measureText(unavailableMark).width) + 16 * scale;
  mark.height = height * scale;
  draw.fillStyle = 'rgb(255 232 219)';
  draw.fillRect(0, 0, mark.width, mark.height);
  draw.font = font;
  draw.fillStyle = 'rgb(166 20 13)';
  draw.fillText(unavailableMark, 8 * scale, (height - 7) * scale);
  const src = mark.toDataURL('image/jpeg', .95);
  const pages = document.querySelectorAll<HTMLElement>(surface === 'cover' ? '.if-cover-sheet' : '.if-print-page');
  await Promise.all(plan.pages.map(async ({ unavailable }, index) => {
    if (!unavailable || !pages[index]) return;
    const strip = document.createElement('div');
    strip.className = 'if-unavailable-mark';
    const image = new Image();
    image.src = src;
    strip.append(image);
    pages[index].append(strip);
    await image.decode();
  }));
}

// Photos load once laid out, each as wide as it shows on the proof sheet, in the presentation's rendition sizes.
function loadProofPhotos(root: HTMLElement, scale: number) {
  for (const image of root.querySelectorAll<HTMLImageElement>('img[data-src]')) {
    image.src = presentationPhotoSource(image.dataset.src!, proofPhotoPixels(image.getBoundingClientRect().width * 25.4 / 96, scale), false);
  }
}
function makeProofPages(root: HTMLElement, sheets: HTMLElement[], sequence: ReturnType<typeof pageSequence>, format: ResolvedFormat,
  spreads: SpreadState[], where: string[], errors: Issue[], options: ProofOptions) {
  const { unit, layout } = proofLayoutFor(format, options.perPage);
  const { margin, header, label, gapX, gapY } = proofSheet;
  const style = document.createElement('style');
  style.textContent = '@page { size: ' + cssMM(layout.page.width) + ' ' + cssMM(layout.page.height) + '; margin: 0; }';
  document.head.append(style);
  document.title = options.title + ' – Proof';
  const perPage = layout.columns * layout.rows;
  const count = Math.ceil(sheets.length / perPage);
  const element = (tag: string, className: string, text?: string) => {
    const node = document.createElement(tag);
    node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  };
  const pages = document.createDocumentFragment();
  for (let p = 0; p < count; p++) {
    const page = element('section', 'if-proof-page');
    page.style.width = cssMM(layout.page.width);
    page.style.height = cssMM(layout.page.height);
    page.style.padding = cssMM(margin);
    const head = element('header', 'if-proof-header');
    head.style.height = cssMM(header);
    head.append(element('span', 'if-proof-title', options.title), element('span', 'if-proof-meta',
      'Proof' + (options.date ? ' · ' + options.date : '') + ' · ' + (p + 1) + ' / ' + count));
    const grid = element('div', 'if-proof-grid');
    grid.style.gridTemplateColumns = 'repeat(' + layout.columns + ', ' + cssMM(layout.cell.width) + ')';
    grid.style.gridAutoRows = cssMM(layout.cell.height);
    grid.style.columnGap = cssMM(gapX);
    grid.style.rowGap = cssMM(gapY);
    for (let i = p * perPage; i < Math.min(sheets.length, (p + 1) * perPage); i++) {
      const side = proofUnit(format, sequence.spreads[i].span);
      const crop = sheetCrop(format, side, 'trim');
      const cell = element('figure', 'if-proof-cell');
      const art = element('div', 'if-proof-art');
      art.style.width = cssMM(unit.width * layout.scale);
      art.style.height = cssMM(unit.height * layout.scale);
      const frame = element('div', 'if-proof-frame');
      frame.style.width = cssMM(crop.widthMm * layout.scale);
      frame.style.height = cssMM(crop.heightMm * layout.scale);
      // A single page keeps its place in the spread: the opening right page on the right.
      if (side === 'right') frame.style.marginLeft = cssMM((unit.width - crop.widthMm) * layout.scale);
      else if (side === 'page') frame.style.marginInline = 'auto';
      const copy = croppedSheet(sheets[i], crop);
      copy.className = 'if-proof-crop';
      copy.style.transform = 'scale(' + layout.scale + ')';
      (copy.firstElementChild as HTMLElement).style.top = cssMM(-crop.y);
      frame.append(copy);
      if (side === 'spread') frame.append(element('div', 'if-proof-fold'));
      art.append(frame);
      const caption = element('figcaption', 'if-proof-label');
      caption.style.height = cssMM(label);
      caption.append(element('span', 'if-proof-where', where[i]));
      const own = errors.filter((issue) => issue.spread === spreads[i].id);
      const missing = own.filter(isUnavailableSource).length;
      const problems = own.length - missing;
      if (missing || problems) caption.append(element('span', 'if-proof-problem',
        [missing ? 'Original unavailable' : '', problems ? problems + (problems === 1 ? ' problem' : ' problems') : ''].filter(Boolean).join(' · ')));
      cell.append(art, caption);
      grid.append(cell);
    }
    page.append(head, grid);
    pages.append(page);
  }
  root.hidden = true;
  document.body.append(pages);
}

// The cover's sheet of a design proof (F-061): the whole wrap, cropped to its trim, with its folds marked, on an A4 sheet
// headed like the spreads' sheets. The proof prints it first.
function makeCoverProofPage(root: HTMLElement, sheet: HTMLElement, geometry: ResolvedCover, errors: Issue[],
  options: { title: string; date: string; page: { width: number; height: number }; scale: number }) {
  const { margin, header, label } = proofSheet;
  const { page: size, scale } = options;
  const style = document.createElement('style');
  style.textContent = '@page { size: ' + cssMM(size.width) + ' ' + cssMM(size.height) + '; margin: 0; }';
  document.head.append(style);
  document.title = options.title + ' – Proof';
  const element = (tag: string, className: string, text?: string) => {
    const node = document.createElement(tag);
    node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  };
  const page = element('section', 'if-proof-page');
  page.style.width = cssMM(size.width);
  page.style.height = cssMM(size.height);
  page.style.padding = cssMM(margin);
  const head = element('header', 'if-proof-header');
  head.style.height = cssMM(header);
  head.append(element('span', 'if-proof-title', options.title), element('span', 'if-proof-meta',
    'Proof' + (options.date ? ' · ' + options.date : '') + ' · Cover'));
  const { trim } = geometry;
  const crop = { x: trim.x - geometry.sheet.x, y: trim.y - geometry.sheet.y, widthMm: trim.width, heightMm: trim.height };
  const cell = element('figure', 'if-proof-cell');
  cell.style.height = cssMM(size.height - 2 * margin - header);
  const frame = element('div', 'if-proof-frame');
  frame.style.width = cssMM(trim.width * scale);
  frame.style.height = cssMM(trim.height * scale);
  const copy = croppedSheet(sheet, crop);
  copy.className = 'if-proof-crop';
  copy.style.transform = 'scale(' + scale + ')';
  (copy.firstElementChild as HTMLElement).style.top = cssMM(-crop.y);
  frame.append(copy);
  for (const x of geometry.folds) {
    const fold = element('div', 'if-proof-fold if-proof-cover-fold');
    fold.style.left = cssMM((x - trim.x) * scale);
    frame.append(fold);
  }
  const caption = element('figcaption', 'if-proof-label');
  caption.style.height = cssMM(label);
  caption.style.width = cssMM(trim.width * scale);
  const panels = (['backFlap', 'back', 'spine', 'front', 'frontFlap'] as const).filter((region) => geometry.regions[region]);
  const names = { backFlap: 'back flap', back: 'back', spine: 'spine', front: 'front', frontFlap: 'front flap' };
  caption.append(element('span', 'if-proof-where', 'Cover · ' + panels.map((region) => names[region]).join(' | ')));
  const missing = errors.filter(isUnavailableSource).length;
  const problems = errors.length - missing;
  if (missing || problems) caption.append(element('span', 'if-proof-problem',
    [missing ? 'Original unavailable' : '', problems ? problems + (problems === 1 ? ' problem' : ' problems') : ''].filter(Boolean).join(' · ')));
  cell.append(frame, caption);
  page.append(head, cell);
  root.hidden = true;
  document.body.append(page);
}

function measuredBounds(node: HTMLElement, sheet: HTMLElement, format: Pick<ResolvedFormat, 'spreadWidth'>) {
  const outer = sheet.getBoundingClientRect(), rect = node.getBoundingClientRect();
  const scale = format.spreadWidth / outer.width;
  return { x: (rect.left - outer.left) * scale, y: (rect.top - outer.top) * scale, width: rect.width * scale, height: rect.height * scale };
}

// A box's own size in mm, before any rotation, as its `data-ppi` measures it (CSS pixels at 96 per inch).
function ownSizeMm(node: HTMLElement) {
  const style = getComputedStyle(node);
  return { width: parseFloat(style.width) * 25.4 / 96, height: parseFloat(style.height) * 25.4 / 96 };
}

function typographyOf(node: HTMLElement) {
  const style = getComputedStyle(node);
  const points = (value: string) => Math.round(parseFloat(value) * 72 / 96 * 100) / 100;
  return { fontFamily: style.fontFamily, fontSizePt: points(style.fontSize),
    lineHeightPt: style.lineHeight === 'normal' ? null : points(style.lineHeight), fontWeight: style.fontWeight, color: style.color };
}

function inspectElements(sheet: HTMLElement, spread: SpreadState, template: Template, format: ResolvedFormat,
  request: ReturnType<typeof inspectionSchema.parse>, photos: Record<string, Dimensions>): ElementInspection {
  const nodes = request.box ? findDeclared(sheet, { box: request.box, page: request.page }) : request.element ? findDeclared(sheet, { element: request.element, page: request.page }) : declaredNodes(sheet).filter(node => !request.page || node.page === request.page);
  if ((request.box || request.element) && !nodes.length) throw new PreviewError('preview-target-not-found',
    notDrawnMessage(sheet, request.box ? { box: request.box, page: request.page } : { element: request.element!, page: request.page }, spread.id));
  const items: ElementMeasurement[] = nodes.slice(request.offset, request.offset + request.limit).map(({ node, kind: declared, id, page }) => {
    // A node on a page belongs to that page's layout and state (validated before inspection); a page that draws a box
    // or element shows a declared layout, never the blank page.
    const state = scopeState(spread, page)!;
    const definition = template.spreads[state.definition!];
    // A drawn box is a declared box or a shown photo set item (src/photo-sets.ts).
    const declaredBox = declared === 'box' ? boxDeclaration(definition, state, id)! : undefined;
    const box = !!declaredBox, kind = declaredBox ? declaredBox.type : 'element';
    const prefix = (box ? 'boxes.' : 'elements.') + id + '.';
    const parameters = declaredBox ? declaredBox.parameters : definition.elements[id].parameters;
    const source = box ? state.boxes[id]?.photo ?? state.boxes[id]?.text : undefined;
    const photo = box && kind === 'photo' ? state.boxes[id]?.photo : undefined;
    return { spread: spread.id, id, ...onPage(page), kind, boundsMm: measuredBounds(node, sheet, format), upright: upright(node, sheet),
      typography: typographyOf(node),
      editPaths: Object.keys(parameters).map((key) => prefix + key), ...(source ? { source } : {}),
      ...(photo ? { print: renderedPrint(node.dataset.ppi, photos[photo], placementIn(state.boxes[id], state.definition!), ownSizeMm(node)) } : {}) };
  });
  return { spread: spread.id, coordinateSpace: 'sheet-bleed-mm', items, total: nodes.length,
    nextOffset: request.offset + items.length < nodes.length ? request.offset + items.length : null };
}

type MmRect = { x: number; y: number; width: number; height: number };
const overlayStyle = (rect: MmRect, extra: Partial<CSSStyleDeclaration>) => ({
  position: 'absolute', left: cssMM(rect.x), top: cssMM(rect.y), width: cssMM(rect.width), height: cssMM(rect.height),
  boxSizing: 'border-box', ...extra,
});

/** Draws requested authoring overlays onto a sheet after all checks and measurements: trim and safe-area guides, and
 * outlined, labelled boxes and elements. Coordinates are millimetres from the sheet's outer bleed corner, so the
 * overlays scale and crop with the artwork. */
function annotationLayer(sheet: HTMLElement) {
  const layer = document.createElement('div');
  Object.assign(layer.style, { position: 'absolute', inset: '0', pointerEvents: 'none', zIndex: '2147483647' });
  const add = (rect: MmRect, extra: Partial<CSSStyleDeclaration>, text?: string) => {
    const node = document.createElement('div');
    Object.assign(node.style, overlayStyle(rect, extra));
    if (text) {
      const tag = document.createElement('span');
      tag.textContent = text;
      Object.assign(tag.style, { position: 'absolute', left: '0', top: '0', background: '#ff6a00', color: '#fff',
        font: '600 2.6mm/1.25 sans-serif', padding: '0 0.8mm', whiteSpace: 'nowrap' });
      node.append(tag);
    }
    layer.append(node);
  };
  sheet.append(layer);
  return add;
}

function annotateSheet(sheet: HTMLElement, format: ResolvedFormat, { guides, labels }: { guides: boolean; labels: boolean }) {
  const add = annotationLayer(sheet);
  if (labels) {
    for (const found of declaredNodes(sheet)) {
      add(measuredBounds(found.node, sheet, format), { border: '0.35mm solid #ff6a00' }, declaredName(found));
    }
  }
  if (guides) {
    const { trim, bleed, safe } = format;
    for (const { trimX, safeLeft, safeRight } of sheetPages(format)) {
      add({ x: trimX, y: bleed.top, width: trim.width, height: trim.height }, { border: '0.3mm solid #e6007e' });
      add({ x: trimX + safeLeft, y: bleed.top + safe.top, width: trim.width - safeLeft - safeRight,
        height: trim.height - safe.top - safe.bottom }, { border: '0.3mm dashed #00a3e0' });
    }
  }
}

// The flowed book stays laid out at its size while the artwork shows its copy. Hiding it with display:none would
// resize every <RenderedImage> in it to nothing, which starts new drawings and revokes the pictures the copy shows.
// Paint containment also keeps position:fixed content of the template inside the hidden book.
function hideArtworkSource(root: HTMLElement) {
  const width = root.getBoundingClientRect().width;
  Object.assign(root.style, { position: 'absolute', left: '-100000px', top: '0', width: width + 'px', visibility: 'hidden',
    contain: 'paint', pointerEvents: 'none' });
  root.inert = true;
  root.setAttribute('aria-hidden', 'true');
}

// Painted just below the artwork in the same frame, so the capture can tell its pixels from an older frame's.
function paintSentinel(sentinel: Sentinel, top: number) {
  for (const old of document.querySelectorAll('.if-capture-sentinel')) old.remove();
  const strip = document.createElement('div');
  strip.className = 'if-capture-sentinel';
  Object.assign(strip.style, { position: 'fixed', left: '0', top: top + 'px', width: sentinelWidth + 'px', height: sentinelStrip.height + 'px',
    display: 'flex', zIndex: '2147483647' });
  for (const color of [sentinel.first, sentinel.second, sentinel.first]) {
    const cell = document.createElement('div');
    Object.assign(cell.style, { width: sentinelStrip.cellWidth + 'px', height: '100%', background: 'rgb(' + color.join(',') + ')' });
    strip.append(cell);
  }
  document.body.append(strip);
}

function renderArtwork(root: HTMLElement, sheets: HTMLElement[], spreads: SpreadState[], sequence: ReturnType<typeof pageSequence>,
  format: ResolvedFormat, artwork: ReturnType<typeof parsePreviewRequest>, fixture?: FixtureMarking) {
  if ('cover' in artwork.target) throw new PreviewError('invalid-preview-request', 'Use the cover renderer for an exterior cover preview.');
  if ('picker' in artwork.target) throw new PreviewError('invalid-preview-request', 'Use the picker renderer for a layout family\'s picker.');
  const { bounds, maxEdge, guides, labels } = artwork;
  const overlays = { ...(guides ? { guides: true as const } : {}), ...(labels ? { labels: true as const } : {}) };
  const annotated = new Set<number>();
  const annotate = (index: number) => {
    if ((guides || labels) && !annotated.has(index)) annotateSheet(sheets[index], format, { guides, labels });
    annotated.add(index);
  };
  // Synthetic fixture artwork is only delivered inside its labelled, bannered contact sheet.
  if (fixture && !('spreads' in artwork.target)) {
    throw new PreviewError('invalid-preview-request', 'Fixture artwork is only available as a labelled contact sheet.');
  }
  if ('spreads' in artwork.target) {
    const targets = artwork.target.spreads.map((spread) => artworkTarget(spreads, sequence, { spread }));
    for (const { index } of targets) annotate(index);
    const crops = targets.map(({ side }) => sheetCrop(format, side, bounds));
    const header = fixture ? fixtureBannerHeight(maxEdge) : 0;
    const grid = contactSheetLayout(crops, maxEdge, artwork.target.columns, header);
    const frame = document.createElement('div');
    frame.className = 'if-artwork';
    Object.assign(frame.style, { width: grid.width + 'px', height: grid.height + 'px', overflow: 'hidden',
      background: fixture ? 'repeating-linear-gradient(135deg, #f2c94c 0 8px, #fbe7a1 8px 16px)' : '#e9e9e9' });
    if (fixture) {
      const banner = document.createElement('div');
      banner.textContent = fixture.banner;
      Object.assign(banner.style, { position: 'absolute', left: '0', top: '0', width: grid.width + 'px', height: header + 'px',
        background: '#1d1d1d', color: '#f2c94c', font: 'bold ' + Math.round(header * 0.55) + 'px/' + header + 'px sans-serif',
        overflow: 'hidden', whiteSpace: 'nowrap', textOverflow: 'ellipsis', textAlign: 'center', letterSpacing: '0.04em' });
      frame.append(banner);
    }
    const cells = targets.map(({ index, spread, side, page }, i) => {
      const { x, y, width, height, label: labelRect } = grid.cells[i], crop = crops[i];
      const image = croppedSheet(sheets[index], crop, { width, height });
      Object.assign(image.style, { position: 'absolute', left: x + 'px', top: y + 'px' });
      const label = fixture ? 'FIXTURE · ' + (fixture.labels[spread] ?? spread) : spread + ' · ' + pageLabel(page);
      const caption = document.createElement('div');
      caption.textContent = label;
      Object.assign(caption.style, { position: 'absolute', left: labelRect.x + 'px', top: labelRect.y + 'px',
        width: labelRect.width + 'px', height: labelRect.height + 'px', font: (fixture ? 'bold ' : '') + '11px/16px sans-serif', color: '#111',
        overflow: 'hidden', whiteSpace: 'nowrap', textOverflow: 'ellipsis', textAlign: 'center' });
      frame.append(image, caption);
      return { x, y, width, height, widthMm: crop.widthMm, heightMm: crop.heightMm, spread, side, page, bounds, label };
    });
    hideArtworkSource(root);
    document.body.append(frame);
    return { frame, metadata: { kind: 'contact-sheet', width: grid.width, height: grid.height, bounds, columns: grid.columns, cells,
      ...(fixture ? { banner: { text: fixture.banner, height: header } } : {}), ...overlays } as PreviewMetadata };
  }
  const target = artworkTarget(spreads, sequence, artwork.target);
  const { index, side, page, spread } = target;
  let crop = sheetCrop(format, side, bounds);
  let detail: PagePreviewMetadata['detail'];
  if ('box' in artwork.target || 'element' in artwork.target) {
    const request = artwork.target;
    const box = 'box' in request ? request.box : undefined, element = 'element' in request ? request.element : undefined;
    const node = findDeclared(sheets[index], box ? { box, page: request.page } : { element: element!, page: request.page })[0]?.node;
    if (!node) throw new PreviewError('preview-target-not-found', notDrawnMessage(sheets[index], box ? { box, page: request.page } : { element: element!, page: request.page }, spread));
    const rect = measuredBounds(node, sheets[index], format), padding = request.paddingMm;
    const x = Math.max(crop.x, rect.x - padding), y = Math.max(crop.y, rect.y - padding);
    const right = Math.min(crop.x + crop.widthMm, rect.x + rect.width + padding);
    const bottom = Math.min(crop.y + crop.heightMm, rect.y + rect.height + padding);
    if (right <= x || bottom <= y) throw new PreviewError('preview-target-not-found', 'The element has no visible area within the requested page bounds.');
    crop = { x, y, widthMm: right - x, heightMm: bottom - y };
    detail = { ...(box ? { box } : { element }), xMm: x, yMm: y };
  }
  annotate(index);
  const { widthMm, heightMm } = crop, scale = maxEdge / Math.max(widthMm, heightMm);
  const width = Math.max(1, Math.round(widthMm * scale)), height = Math.max(1, Math.round(heightMm * scale));
  const frame = croppedSheet(sheets[index], crop, { width, height });
  hideArtworkSource(root);
  document.body.append(frame);
  return { frame, metadata: { width, height, widthMm, heightMm, bounds, spread, side, page, ...(detail ? { detail } : {}), ...overlays } as PreviewMetadata };
}

// Font faces that were requested but could not be loaded. The book renders with a fallback font instead.
function fontFailures() {
  return [...new Set([...document.fonts].filter((font) => font.status === 'error')
    .map((font) => font.family.replace(/^["']|["']$/g, '')))].sort();
}

// The pictures in `root` to wait for: HTML images with a source, and SVG <image> references, such as a PhotoBox render
// callback draws. An SVG image is loaded through a detached HTML image with the same URL, which the SVG then shares
// from the cache; `pictureSource` maps it back to the SVG element for error reports.
const pictureSource = new WeakMap<HTMLImageElement, Element>();
function decodable(root: ParentNode): HTMLImageElement[] {
  const html = [...root.querySelectorAll<HTMLImageElement>('img[src]')];
  const svg = [...root.querySelectorAll<SVGImageElement>('image')].flatMap((node) => {
    const href = node.getAttribute('href') ?? node.getAttributeNS('http://www.w3.org/1999/xlink', 'href');
    if (!href) return [];
    const proxy = new Image();
    proxy.alt = node.getAttribute('aria-label') ?? '';
    proxy.src = new URL(href, document.baseURI).href;
    pictureSource.set(proxy, node);
    return [proxy];
  });
  return [...html, ...svg];
}

// Flows one text through the boxes of its chain, in order, and reports what the flow finds: a missing source or header,
// a composition that fails, text left over and boxes it leaves empty. `boxesOf` gives a drawn sheet's boxes by key, as
// validateSpread returns them. A text on the cover is a chain of its own box, which nothing continues (textAssignments).
// A standalone capture that discards findings passes `diagnostics = false`: the text still takes its language, composes
// and flows into its boxes, while the checks that only build errors and warnings are skipped.
function flowText(template: Template, book: RenderProject, source: string, chain: readonly TextTarget[], boxesOf: (spread: string) => Map<string, HTMLElement>,
  located: (spread: string, text: string) => Issue, errors: Issue[], warnings: Issue[], diagnostics = true) {
  const first = chain[0];
  if (book.texts[source] === undefined) {
    if (diagnostics) errors.push({ ...located(first.spread, 'Missing text ' + source + '.'), code: 'text-source-missing', ...onPage(first.page), box: first.box, source, sourceKind: 'markdown',
      suggestion: 'Restore ' + (book.project.texts[source] ? sourcePath(book.project.texts[source]) : 'the Markdown file') + ', or assign another text to box ' + first.box + '.' });
    return;
  }
  const { error: header, meta } = splitFrontmatter(book.texts[source]);
  if (diagnostics && header) {
    const path = book.project.texts[source] ? sourcePath(book.project.texts[source]) : source;
    warnings.push({ ...located(first.spread, 'The header of ' + path + ' cannot be read: ' + header.message + ' (line ' + header.line + ').'),
      code: 'text-frontmatter-invalid', ...onPage(first.page), box: first.box, source, details: { line: header.line, path },
      suggestion: 'Fix the YAML between the opening and closing --- lines of ' + path + '. Until then the layout shows it without its header fields.' });
  }
  // A box drawn over several rectangles flows through each in turn; `groups` tells the flow which belong together.
  let next = 0;
  const stages = chain.flatMap(({ spread, page, box }, index) => {
    const all = boxesOf(spread), key = (page ? page + ':' : '') + box, together = aligned(all.get(key)!);
    let group = next++;
    return rectsOf(all, key).map((node) => { const stage = { node, group, index }; if (!together) group = next++; return stage; });
  });
  const boxes = stages.map(({ node }) => node);
  const path = book.project.texts[source] ? sourcePath(book.project.texts[source]) : source;
  // A `lang` header sets the text's language in every box it flows through, before the flow measures it (API-024).
  const textLang = meta?.lang === undefined ? undefined : languageTag(meta.lang);
  if (diagnostics && meta?.lang !== undefined && !textLang) {
    warnings.push({ ...located(first.spread, 'The lang header of ' + path + ' is not a language tag: ' + JSON.stringify(meta.lang) + '.'),
      code: 'text-lang-invalid', ...onPage(first.page), box: first.box, source, details: { path },
      suggestion: languageHint + ' Until then the text is set in the language of its box.' });
  }
  for (const node of boxes) {
    const lang = textLang ?? node.dataset.boxLang;
    if (lang) node.lang = lang;
    else node.removeAttribute('lang');
  }
  // The box a text starts in decides its composition. A later box that names another is styled for a structure
  // the text does not have there.
  if (diagnostics) {
    const named = (name?: string) => name ? 'composition ' + name : 'no composition';
    for (const other of chain) {
      if (other.composition === first.composition) continue;
      warnings.push({ ...located(other.spread, 'Text from ' + path + ' starts in a box with ' + named(first.composition) + ', but box ' + other.box + ' names ' + named(other.composition) + '. The text keeps the first.'),
        code: 'text-composition-mixed', ...onPage(other.page), box: other.box, source,
        details: { composition: first.composition ?? '', boxComposition: other.composition ?? '', path },
        suggestion: 'Use layouts whose boxes name the same composition for every part of the text, or start the text in the layout whose composition it should have.' });
    }
  }
  let html: string;
  try { html = textHtml(template, book, source, first.composition, first.spread, first.page); } catch (error) {
    if (diagnostics) errors.push({ ...located(first.spread, 'Composition ' + first.composition + ' could not compose ' + path + ': ' + (error instanceof Error ? error.message : String(error))),
      code: 'text-composition-failed', ...onPage(first.page), box: first.box, source, details: { composition: first.composition ?? '', path },
      suggestion: 'Fix the composition ' + first.composition + ' in the template. Until then the text flows as plain Markdown.' });
    html = markdownToHtml(book.texts[source], textDialect(book.project.texts, source));
  }
  const result = flow.run(html, boxes, 'columns', stages.map(({ group }) => group));
  if (!diagnostics) return;
  // With alignHeads a rectangle can be too short for the room the opening head takes: it holds no text, and the flow
  // goes on in the next rectangle or box.
  result.results.forEach(({ bandBlocked }, i) => {
    if (!bandBlocked) return;
    const target = chain[stages[i].index];
    const rect = stages.slice(0, i).filter(({ index }) => index === stages[i].index).length + 1;
    warnings.push({ ...located(target.spread, 'Rectangle ' + rect + ' of box ' + target.box + ' is too short for the room the head that opens it takes, so it holds no text from ' + path + '.'),
      code: 'text-band-too-tall', ...onPage(target.page), box: target.box, source, details: { rect, path },
      suggestion: 'Make rectangle ' + rect + ' of box ' + target.box + ' taller than the opening head, shorten the head, or remove alignHeads.' });
  });
  const overflow = result.overflowText.trim();
  // A rectangle left empty by the room it reserves gives its text back to the queue: nothing is lost there.
  if (overflow || result.results.some(({ failed, unresolved, bandBlocked }) => failed || (unresolved && !bandBlocked))) {
    const last = chain.at(-1)!;
    // A text on the cover ends there: no spread can continue it.
    const cover = last.spread === coverInstance;
    errors.push({ ...located(last.spread, 'Text from ' + (book.project.texts[source] ? sourcePath(book.project.texts[source]) : source) +
      (cover ? ' does not fit in box ' + last.box + ' on the cover.' : ' does not fit; add a spread that continues it.')),
      code: 'text-overflow', ...onPage(last.page), box: last.box, source,
      details: { overflowCharacters: overflow.length, boxes: chain.length, path: book.project.texts[source] ? sourcePath(book.project.texts[source]) : '' },
      suggestion: cover ? 'Shorten the text, reduce its size or enlarge box ' + last.box + ' in the cover layout; a cover text does not continue on a spread.'
        : 'Insert a spread after ' + last.spread + ' with a markdown box and assign text ' + source +
        ' to it so the flow continues, or enlarge the boxes, reduce the text size or shorten the text.' });
  } else {
    // The text ends before its last boxes: they are assigned but print nothing, space the book could use.
    const used = chain.map((_, index) => stages.some((stage) => stage.index === index && !!stage.node.textContent?.trim()));
    const ends = used.lastIndexOf(true);
    chain.forEach((target, i) => {
      if (ends < 0 || i <= ends) return;
      const path = book.project.texts[source] ? sourcePath(book.project.texts[source]) : source;
      warnings.push({ ...located(target.spread, 'Text from ' + path + ' ends before box ' + target.box + ', which stays empty.'),
        code: 'text-box-unused', ...onPage(target.page), box: target.box, source,
        details: { part: i + 1, parts: chain.length, path },
        suggestion: 'Remove text ' + source + ' from box ' + target.box + ' on ' + target.spread +
          ' and use the space for something else, such as another layout for that page, or lengthen the text.' });
    });
  }
}

// The HTML a text flows as: its Markdown, or what the composition named by the box it starts in makes of its blocks.
// The composition renders off the page, once per text, before the flow.
function textHtml(template: Template, book: RenderProject, source: string, composition: string | undefined, spread: string, page?: PageSide) {
  if (!composition) return markdownToHtml(book.texts[source], textDialect(book.project.texts, source));
  const { element, blocks } = textComposition(template, book, composition, book.texts[source], spread, page, textDialect(book.project.texts, source));
  const host = document.createElement('div');
  let failure: { error: unknown } | undefined;
  const fail = (error: unknown) => { failure ??= { error }; };
  const react = createRoot(host, { onUncaughtError: fail, onCaughtError: fail });
  let staged = '';
  try {
    flushSync(() => react.render(element));
    staged = host.innerHTML;
  } finally {
    react.unmount();
  }
  if (failure) throw failure.error;
  return composeHtml(staged, blocks);
}

// Waits for fonts and photos so measurements and text flow see final metrics.
// `frames`: false where nothing is measured afterwards.
async function settle(images: HTMLImageElement[], frames = true) {
  // A font that fails to load is reported by `fontFailures` rather than aborting the render.
  const [, decoded] = await Promise.all([
    Promise.allSettled([...document.fonts].map((font) => font.load())),
    Promise.allSettled(images.map((img) => img.decode())),
  ]);
  await document.fonts.ready;
  if (!frames) return decoded;
  // Hidden frames may not get animation frames; the timeout keeps the render from stalling.
  await new Promise<void>((resolve) => {
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()));
    setTimeout(resolve, 100);
  });
  return decoded;
}

// `stopped`: resolved when nobody wants the previews any more, so that a batch does not wait for its pictures then.
async function finishLayoutPreviews(root: HTMLElement, query = new URLSearchParams(location.search), stopped?: Promise<void>) {
  performance.mark('tiles.laidout');
  await settleRestoredImages();
  performance.mark('tiles.restored');
  const sentinel = parseSentinel(query.get('sentinel'));
  if (sentinel && window.parent === window) {
    // Nobody looks at the rest either.
    if (await (stopped ? Promise.race([settleRenderedImages(), stopped.then(() => 'stopped')]) : settleRenderedImages()) === 'stopped') return;
    performance.mark('tiles.maps');
    // The strip is painted in the same frame as the pictures.
    await settle(decodable(root), false);
    paintSentinel(sentinel, window.imageflowLayoutGeometry!.height);
  }
  if (sentinel || isRefit()) await afterPaint();
  performance.mark('tiles.painted');
}

type SharedPanelRender = {
  react: ReturnType<typeof createRoot>;
  sequence: ReturnType<typeof pageSequence>;
  index: ReturnType<typeof bookIndex>;
  query: URLSearchParams;
  getError: () => unknown;
  // False once a newer batch has been asked for: the run stops at its next pause and leaves the page to that batch.
  current: () => boolean;
  stopped: Promise<void>;
};

// Renders one spread in every layout of the template, carrying its content over the way switching layouts does.
// Markdown boxes show their source from the beginning; the previews are for choosing a layout, not for proofing.
async function renderLayouts(root: HTMLElement, book: RenderProject, template: Template, info: TemplateInfo, spreadId: string, side?: PageSide, shared?: SharedPanelRender) {
  const { spreads } = book.project;
  const index = spreads.findIndex(({ id }) => id === spreadId);
  if (index < 0) throw new Error('Spread does not exist.');
  const format = resolveFormat(template.format);
  const sequence = shared?.sequence ?? pageSequence(spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format);
  // A preview is the spread itself in another layout: switching only changes which of its content is shown.
  // A family with its own picker shows one preview, which stands for the family.
  const position = { index, count: spreads.length };
  const previews = editorLayoutPreviews(template.spreads, spreads[index], template.layoutFamilies, template.format, position, side, true)
    .sort((a, b) => Number(template.spreads[b].span === 'spread') - Number(template.spreads[a].span === 'spread'))
    .map((definition) => {
      const layout = template.spreads[definition];
      const required = spanRequiredAt(index, spreads.length, template.format);
      const wantedSide = required === 'left' || required === 'right' ? required : side ?? 'left';
      const previewSide = layout.span === 'page' && layout.sides && !layout.sides.includes(wantedSide) ? layout.sides[0] : wantedSide;
      const target = editorLayoutTarget(template.spreads, definition, template.format, position, previewSide);
      const planned = planLayoutChange(spreads[index], target, template.spreads).spread;
      const pageLayout = template.spreads[definition].span === 'page';
      // A page candidate is shown alone, with its side's values after the actual change planner has run. The facing
      // page remains in the planned sheet for switching, but has no place in this single-page thumbnail.
      const state = target.page ? scopeSpread(planned, target.page)! : planned;
      const spread = { ...state, id: definition };
      const page = pageLayout && format.facingPages ? { [previewSide]: sequence.spreads[index].page[previewSide] ?? sequence.spreads[index].page.left ?? sequence.spreads[index].page.right } : sequence.spreads[index].page;
      return { definition, span: pageLayout ? 'page' : template.spreads[definition].span, spread, planned, targetPage: target.page, page,
        crop: format.facingPages && pageLayout ? previewSide : undefined };
    });
  // The spread's own layout, or its page's: its preview draws its pictures as they are (RenderedImage).
  const current = side && spreads[index].split ? spreads[index].pages?.[side]?.definition : spreads[index].definition;
  // Previews read the anchors of the book as saved, so a contents layout shows the real pages.
  const anchors = shared?.index ?? bookIndex(book, template, sequence);
  const offerBlank = format.facingPages && spanRequiredAt(index, spreads.length, template.format) === 'spread';
  root.className = 'if-preview';
  let localError: unknown;
  const react = shared?.react ?? createRoot(root, { onUncaughtError: (error) => { localError = error; } });
  const renderError = () => shared ? shared.getError() : localError;
  const renderPreviewList = (facing: FacingResolution) => <>{previews.map(({ definition, span, spread, page }) => (
    <div className="if-spread-container" data-layout-units={span === 'spread' ? 2 : 1} data-span={span} data-spread={definition} data-layout={definition} key={definition}
      data-current-layout={definition === current ? '' : undefined}>
      <SpreadView book={book} spread={spread} template={template} format={format} positions={{}}
        page={page} index={anchors} renderPhotos bookSpread={spreads[index].id} facing={facing} />
    </div>
  ))}{offerBlank && <div className="if-spread-container" data-layout-units="1" data-spread="__blank__">
    <div className="if-sheet if-blank-layout" style={{ width: cssMM(format.trim.width + (format.facingPages ? format.bleed.outside : 0)), height: cssMM(format.height) }}>
      <div className="if-spread" style={{ left: 0, top: 0, width: '100%', height: '100%' }} />
    </div>
  </div>}</>;
  const previewRequested = new Set<string>();
  pauseRenderedImages(true);
  try {
    flushSync(() => react.render(renderPreviewList({ requested: previewRequested })));
    if (renderError()) throw renderError();
    performance.mark('tiles.react');
    const needed = format.facingPages ? previews.filter(({ definition, targetPage, crop, planned }) => {
      if (!targetPage || !crop || !previewRequested.has(definition + ':' + crop)) return false;
      const other = targetPage === 'left' ? 'right' : 'left';
      return !!planned.pages?.[other]?.definition;
    }) : [];
    if (needed.length) {
      await document.fonts.ready;
      if (shared && !shared.current()) return;
      // Key by side and planned facing state: different candidates splitting a full spread can move different content
      // onto the opposite page, so each distinct planned facing page is measured on its own.
      const measuredByFacing = new Map<string, FacingPage | undefined>();
      const resolved = new Map<string, FacingPage>();
      for (const { definition, targetPage, crop, planned } of needed) {
        const other: PageSide = targetPage === 'left' ? 'right' : 'left';
        const facingState = planned.pages?.[other];
        const facingKey = JSON.stringify([other, facingState ?? null]);
        if (!measuredByFacing.has(facingKey)) {
          let measured: FacingPage | undefined;
          if (facingState?.definition && Object.hasOwn(template.spreads, facingState.definition)) {
            const host = document.createElement('div');
            host.style.cssText = 'position:fixed;left:-100000px;top:0;visibility:hidden;pointer-events:none;';
            document.body.append(host);
            let tempFailed = false;
            const tempRoot = createRoot(host, {
              onUncaughtError: () => { tempFailed = true; },
              onCaughtError: () => { tempFailed = true; },
            });
            const facingAsked = new Set<string>();
            try {
              // Render as a split sheet with only the facing side so LayoutView receives side={other} and scopePage={other}.
              flushSync(() => tempRoot.render(<SpreadView book={book}
                spread={{ ...planned, split: true, pages: { [other]: facingState } }}
                template={template} format={format} positions={{}}
                page={sequence.spreads[index].page} index={anchors} renderPhotos={false}
                bookSpread={spreads[index].id} facing={{ requested: facingAsked }} />));
              const pageEl = host.querySelector<HTMLElement>('[' + pageAttribute + '="' + other + '"] .if-page');
              if (!tempFailed && pageEl && facingAsked.size === 0) {
                measured = measureFacingPage(pageEl, planned, other, book, template, format, {});
              }
            } catch {
              measured = undefined;
            } finally {
              tempRoot.unmount();
              host.remove();
            }
          }
          measuredByFacing.set(facingKey, measured);
        }
        const measured = measuredByFacing.get(facingKey);
        if (measured && crop) resolved.set(definition + ':' + crop, measured);
      }
      if (resolved.size) {
        flushSync(() => react.render(renderPreviewList({ resolved })));
        if (renderError()) throw renderError();
      }
    }
  } finally {
    pauseRenderedImages(false);
  }
  performance.mark('tiles.facing');
  await settle(decodable(root));
  performance.mark('tiles.photos');
  if (shared && !shared.current()) return;
  const containers = root.querySelectorAll<HTMLElement>('.if-spread-container');
  const sheets = previews.map(({ definition, spread, crop }, n) => {
    const { sheet, boxes } = validateSpread(containers[n], spread, template, format, definition, [], []);
    const sources = new Map<string, { targets: HTMLElement[]; groups: number[]; next: number; composition?: string }>();
    const order = Object.entries(template.spreads[definition].boxes).flatMap(([id, box]) => box.type === 'photoSet' ? [] : [[id, box] as const])
      .sort(([, a], [, b]) => (a.flowOrder ?? 1) - (b.flowOrder ?? 1));
    for (const [box, { composition }] of order) {
      const source = spread.boxes[box]?.text;
      if (!source || book.texts[source] === undefined || !boxes.has(box)) continue;
      const entry = sources.get(source) ?? sources.set(source, { targets: [], groups: [], next: 0, composition }).get(source)!;
      const together = aligned(boxes.get(box)!);
      let group = entry.next++;
      for (const rect of rectsOf(boxes, box)) { entry.targets.push(rect); entry.groups.push(group); if (!together) group = entry.next++; }
    }
    for (const [source, { targets, groups, composition }] of sources) {
      let html: string;
      // A preview has nowhere to report a failing composition; the book's own render does.
      try { html = textHtml(template, book, source, composition, spreads[index].id); } catch { html = markdownToHtml(book.texts[source], textDialect(book.project.texts, source)); }
      flow.run(html, targets, 'columns', groups);
    }
    if (crop) {
      const page = sheetPages(format).find(({ side }) => side === crop)!;
      const artwork = sheet.querySelector<HTMLElement>('.if-spread')!;
      // Keep page-local rendering and mirrored insets from the original format, while displaying only one page.
      sheet.style.width = cssMM(page.bleedWidth);
      artwork.style.left = cssMM(sheetBleed(format).left - page.bleedX);
    }
    return { spread: definition, sheet };
  });
  if (offerBlank) sheets.push({ spread: '__blank__', sheet: containers[containers.length - 1].querySelector<HTMLElement>('.if-sheet')! });
  layoutBook(root, sheets, 'layouts', format);
  await finishLayoutPreviews(root, shared?.query, shared?.stopped);
  if (shared && !shared.current()) return;
  publish({ state: 'ready', template: info, pages: sequence.count, units: [], errors: [], warnings: [], flow: {}, anchors: anchors.anchors });
}

// Loads the photos of spreads within a screen of the visible range and unloads those more than three screens
// away, so memory and the work per edit follow what is on screen rather than the length of the book.
type Viewport = { top: number; bottom: number; left: number; right: number; spreads?: Set<string> };
// Loads the photos of spreads within a screen's distance of the visible area, in both directions, and unloads those
// far from it.
function photoLoader(root: HTMLElement, visible: () => Viewport | undefined) {
  const containers = [...root.querySelectorAll<HTMLElement>('.if-spread-container')];
  return () => {
    const profileStart = import.meta.env.IMAGEFLOW_PROFILE ? performance.now() : 0;
    const range = visible() ?? { top: 0, bottom: screen.height, left: 0, right: screen.width };
    if (range.bottom <= range.top || range.right <= range.left) return [];
    const height = Math.max(1, range.bottom - range.top);
    const width = Math.max(1, range.right - range.left);
    const loading: HTMLImageElement[] = [];
    for (const container of containers) {
      const { top, bottom, left, right } = container.getBoundingClientRect();
      const within = (distance: number) => bottom > range.top - distance * height && top < range.bottom + distance * height &&
        right > range.left - distance * width && left < range.right + distance * width;
      const near = within(1);
      const far = !within(3);
      for (const img of container.querySelectorAll<HTMLImageElement>('img[data-src]')) {
        if (near && !img.getAttribute('src')) {
          img.src = img.dataset.src!;
          loading.push(img);
        } else if (far && img.getAttribute('src')) img.removeAttribute('src');
      }
      // Boxes with a render callback draw their photo only while near the screen, and drop it when far away.
      for (const box of container.querySelectorAll<HTMLElement>('[data-photo-render="custom"]')) {
        const shown = box.dataset.near === '';
        if (near && !shown) {
          box.dataset.near = '';
          box.dispatchEvent(new CustomEvent(photoNearEvent, { detail: true }));
          loading.push(...decodable(box));
        } else if (far && shown) {
          delete box.dataset.near;
          box.dispatchEvent(new CustomEvent(photoNearEvent, { detail: false }));
        }
      }
    }
    if (import.meta.env.IMAGEFLOW_PROFILE) performance.measure('imageflow.photoLoader', { start: profileStart, end: performance.now() });
    return loading;
  };
}

// Runs a template-supplied editor: an element's, or a document editor opened from a spread. The component edits a
// draft of the editor's parameters; the frame reports the draft, its height, and commit or cancel to the app, which
// validates and saves. The frame never changes project data itself. Its read-only context follows the book: the app
// names each newer render session, and the frame recomputes the context from it.
// Identifies the project's files and their contents, so a changed file refreshes an open editor. A short hash keeps
// large files out of the key.
function filesKey(book: RenderProject) {
  return JSON.stringify(Object.entries(book.files).map(([id, found]) => {
    const text = found.text ?? '';
    let hash = 2166136261;
    for (let i = 0; i < text.length; i++) hash = Math.imul(hash ^ text.charCodeAt(i), 16777619);
    return [id, book.project.files[id], found.problem ?? '', text.length, hash >>> 0];
  }));
}

// Custom editors and layout pickers live in their own frames. Let a control consume the key first.
function editorFrameKeys(commit: () => void, cancel: () => void) {
  window.addEventListener('keydown', (event) => {
    if (event.defaultPrevented || composingKey(event)) return;
    if (event.key === 'Escape') {
      event.preventDefault();
      cancel();
    } else if (appliesOnReturn(event, true)) {
      event.preventDefault();
      commit();
    }
  });
}

function renderEditor(root: HTMLElement, book: RenderProject, template: Template, spreadId: string, target: { element: string } | { editor: string }, readOnly: boolean,
  presentation: EditorPresentation, page?: import('./project').PageSide) {
  // The sheet the editor was opened from, a spread or the cover, with the layouts it reads (sheetTemplate).
  const spread = scopeSpread(sheetIn(book.project, spreadId), page);
  const layout = spread && sheetTemplate(template, spreadId).spreads[spread.definition];
  const documentEditor = 'editor' in target && Object.hasOwn(template.editors ?? {}, target.editor) ? template.editors![target.editor] : undefined;
  const element = 'element' in target ? layout?.elements[target.element] : undefined;
  const elementId = 'element' in target ? target.element : '';
  const editor = documentEditor ?? element?.editor;
  const opened = editorContext(book, template, spreadId, page);
  if (!spread || !layout || !editor || !opened || (!documentEditor && !element)) throw new Error('This element has no editor.');
  // The editor's own scope: the element's parameters, or the document's for a document editor.
  const declared = documentEditor ? template.parameters : element!.parameters;
  const saved = documentEditor ? resolveParams(template.parameters, book.project.params) : resolveParams(element!.parameters, spread.elements[elementId]?.params ?? {});
  const savedSpread = resolveParams(layout.parameters, spread.params);
  const ownedSpread = documentEditor ? [] : element!.editor?.spread ?? [];
  const claimed = (values: Values) => Object.fromEntries(editor.parameters.map((key) => [key, values[key]]));
  const claimedSpread = (values: Values) => Object.fromEntries(ownedSpread.map((key) => [key, values[key]]));
  let seen = opened.context;
  let contextKey = opened.key;
  let updateContext: ((context: EditorContext) => void) | undefined;
  // Inline, the frame is the element's own rectangle at its printed size, which the app scales with the page; it
  // reports the scale as --if-inline-scale, so UI in the editor can keep its screen size.
  root.className = presentation === 'inline' ? 'if-editor if-editor-inline' : 'if-editor';
  // The project's file registry for file controls. An import adds to it, so it is state the host can update.
  let projectFiles = book.project.files;
  let updateFiles: ((files: Record<string, SourceReference>) => void) | undefined;

  // The draft lives outside React so set() followed directly by commit() sends the newest values, before React
  // has rendered them. Every message is posted in order, and commit carries the draft as well. The element's and
  // the layout's parameters are separate drafts, since the same ID can name a parameter in each scope.
  let draft: Values = saved;
  let spreadDraft: Values = savedSpread;
  let changed = false;
  let failed = false;
  const fail = (error: unknown) => {
    if (failed) return;
    failed = true;
    const reason = error instanceof Error ? error.message : String(error);
    post({ state: 'error', message: 'The editor stopped working: ' + reason });
  };
  const drafts = () => changed ? { values: claimed(draft), spread: claimedSpread(spreadDraft) } : { values: {}, spread: {} };
  const commit = () => {
    try { (window.document.activeElement as HTMLElement | null)?.blur?.(); }
    catch (error) { fail(error); }
    if (!failed) post({ type: 'editor-commit', ...drafts() });
  };
  const cancel = () => post({ type: 'editor-cancel' });
  let update: ((values: { element: Values; spread: Values }) => void) | undefined;
  // A change set() cannot apply (another parameter, or an invalid value) is ignored, as untyped template code would
  // otherwise lose it silently. Each problem is reported once: in the console for the author, and to the dialog,
  // which shows it without blocking Done.
  const reported = new Set<string>();
  const warn = (message: string) => {
    if (reported.has(message)) return;
    reported.add(message);
    console.warn('ImageFlow: ' + message);
    post({ type: 'editor-warning', message });
  };
  const changes = (scope: 'element' | 'spread', next: Values) => {
    if (readOnly || failed) return;
    const owned = scope === 'element' ? editor.parameters : ownedSpread;
    const parameters = scope === 'element' ? declared : layout.parameters;
    const { allowed, rejected } = editorChanges(parameters, owned, next, scope, documentEditor ? 'document' : 'element');
    for (const { message } of rejected) warn(message);
    if (!Object.keys(allowed).length) return;
    if (scope === 'element') draft = { ...draft, ...allowed };
    else spreadDraft = { ...spreadDraft, ...allowed };
    changed = true;
    post({ type: 'editor-draft', values: claimed(draft), spread: claimedSpread(spreadDraft) });
    update?.({ element: draft, spread: spreadDraft });
  };
  const set = (next: Values) => changes('element', next);
  const setSpread = (next: Values) => changes('spread', next);

  // File imports run in the app, which owns the project; it answers with the new file's ID. The frame then reloads
  // the project's files, so `file(id)` and the file controls see the new file at once.
  let requests = 0;
  const pending = new Map<number, (id: string | undefined) => void>();
  const importFile = (accept: readonly string[], mode?: ImportMode) => {
    if (readOnly || failed || !Array.isArray(accept)) return Promise.resolve(undefined);
    const request = ++requests;
    post({ type: 'editor-import', request, accept: accept.filter((extension) => typeof extension === 'string'), mode });
    return new Promise<string | undefined>((resolve) => pending.set(request, resolve));
  };
  // A newer render session of the book: recompute the context from it. Only the newest request counts, and the
  // component rerenders only when something it can see changed. A spread that is gone keeps the last context; the
  // app closes the editor.
  let contextRequests = 0;
  const refreshContext = (session: string, measurements: unknown) => {
    const request = ++contextRequests;
    void fetch('/render/' + session + '/data').then((response) => response.json()).then((latest: RenderProject) => {
      if (request !== contextRequests || failed) return;
      // The latest book may have chosen another format; the context follows it like the book render does.
      const next = refreshedEditorContext(latest, template, spreadId, page);
      if (!next) return;
      const measured = withEditorGeometry(next.context, measurements);
      // The project's files count too: an editor reading `file(id)` shows the file's current content.
      const key = next.key + JSON.stringify(Object.fromEntries(Object.entries(measured.elements).map(([id, element]) => [id, element.rect])))
        + filesKey(latest);
      if (key === contextKey) return;
      setTemplateFiles(latest.files);
      projectFiles = latest.project.files;
      updateFiles?.(projectFiles);
      seen = measured;
      contextKey = key;
      updateContext?.(seen);
    }).catch(() => undefined);
  };
  window.addEventListener('message', (event) => {
    if (event.origin !== editorURL.slice(0, -1)) return;
    if (event.data?.type === 'editor-context') {
      if (typeof event.data.project === 'string' && /^[\w-]+$/.test(event.data.project)) refreshContext(event.data.project, event.data.elementRects);
      return;
    }
    if (event.data?.type === 'editor-scale') {
      const scale = Number(event.data.scale);
      if (Number.isFinite(scale) && scale > 0) root.style.setProperty('--if-inline-scale', String(scale));
      return;
    }
    if (event.data?.type === 'editor-flush') {
      // Closing the panel finishes a field that applies on blur, through set(), before confirming the close.
      // A failure is reported instead; earlier live changes remain saved.
      const request = event.data.request;
      if (typeof request !== 'number') return;
      try { (window.document.activeElement as HTMLElement | null)?.blur?.(); }
      catch (error) { fail(error); }
      if (!failed) post({ type: 'editor-flushed', request, ...drafts() });
      return;
    }
    if (event.data?.type === 'editor-values') {
      // The dialog's generated controls, for the element's other parameters: shown to the component, never claimed.
      const values = event.data.values && typeof event.data.values === 'object' ? event.data.values as Values : {};
      const others = Object.entries(values).filter(([key, value]) => !editor.parameters.includes(key) &&
        Object.hasOwn(declared, key) && isParameterValue(declared[key], value));
      if (!others.length) return;
      draft = { ...draft, ...Object.fromEntries(others) };
      update?.({ element: draft, spread: spreadDraft });
      return;
    }
    if (event.data?.type === 'editor-click' && presentation === 'inline') {
      // The click on the page that opened this editor, at the same place in it.
      const { x, y, altKey } = event.data;
      if (!Number.isFinite(x) || !Number.isFinite(y)) return;
      const target = window.document.elementFromPoint(x, y);
      if (!(target instanceof HTMLElement)) return;
      target.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window, clientX: x, clientY: y, altKey: !!altKey }));
      return;
    }
    if (event.data?.type === 'editor-files') {
      // A file the app's controls imported for this element: the frame reads the project's files again.
      const session = typeof event.data.project === 'string' && /^[\w-]+$/.test(event.data.project) ? event.data.project : undefined;
      if (session) void fetch('/render/' + session + '/data').then((response) => response.json()).then((latest: RenderProject) => {
        setTemplateFiles(latest.files);
        projectFiles = latest.project.files;
        updateFiles?.(projectFiles);
        post({ type: 'editor-files-loaded' });
      }).catch(fail);
      return;
    }
    if (event.data?.type !== 'editor-imported') return;
    const resolve = pending.get(event.data.request);
    if (!resolve) return;
    pending.delete(event.data.request);
    const id = typeof event.data.id === 'string' ? event.data.id : undefined;
    const session = typeof event.data.project === 'string' && /^[\w-]+$/.test(event.data.project) ? event.data.project : undefined;
    if (!id || !session) return resolve(undefined);
    // The import started a new render session for the project; this frame keeps its own, so read the files there.
    void fetch('/render/' + session + '/data').then((response) => response.json()).then((latest: RenderProject) => {
      setTemplateFiles(latest.files);
      projectFiles = latest.project.files;
      updateFiles?.(projectFiles);
      resolve(id);
    }).catch(fail);
  });

  const EditorValues = React.createContext({ element: draft, spread: spreadDraft });
  // The app's control for one of this editor's parameters, writing to the draft like `set` (or `setSpread`).
  // For a list, `item` and `field` name one field of one item (by its ID), and the control writes the whole list with
  // that field changed.
  // Item IDs a list's controls have shown: a control for one of them renders nothing once the item is removed, while
  // an ID never seen is a mistake in the editor.
  const seenItems = new Set<string>();
  function Control({ parameter, label, scope = 'element', itemId: item, field }: { parameter: string; label?: string; scope?: 'element' | 'spread'; itemId?: string; field?: string }) {
    const values = React.useContext(EditorValues)[scope === 'spread' ? 'spread' : 'element'];
    const [owned, parameters] = scope === 'spread' ? [ownedSpread, layout!.parameters] : [editor!.parameters, declared];
    const param = owned.includes(parameter) && Object.hasOwn(parameters, parameter) ? parameters[parameter] : undefined;
    if (!param) throw new Error(unknownControl(parameter, owned, scope));
    const value = resolveValue(param, values[parameter]);
    const write = (next: Values[string]) => changes(scope === 'spread' ? 'spread' : 'element', { [parameter]: next });
    if (item !== undefined || field !== undefined) {
      if (param.type !== 'list') throw new Error('Control ' + parameter + ' is not a list, so it takes no itemId or field.');
      const items = value as ListItem[];
      const fieldParam = field !== undefined && Object.hasOwn(param.item, field) ? param.item[field] : undefined;
      if (!fieldParam) throw new Error('Control ' + parameter + ' needs field, one of: ' + Object.keys(param.item).join(', ') + '.');
      if (typeof item !== 'string') throw new Error('Control ' + parameter + ' with field ' + field + ' needs itemId, the id of one of its items.');
      const key = scope + ' ' + parameter + ' ';
      for (const { id } of items) seenItems.add(key + id);
      const current = items.find(({ id }) => id === item);
      // An item that was just removed renders nothing rather than failing the editor; an unknown ID is a mistake.
      if (!current) {
        if (seenItems.has(key + item)) return null;
        throw new Error('Control ' + parameter + ' has no item ' + JSON.stringify(item) + '. Use the id of one of its items.');
      }
      return React.createElement('fieldset', { className: 'if-control', disabled: readOnly },
        React.createElement(Field, { param: label ? { ...fieldParam, label } : fieldParam, value: current[field!],
          change: (next) => write(items.map((other) => other.id === item ? { ...other, [field!]: next as ListItem[string] } : other)) }));
    }
    return React.createElement('fieldset', { className: 'if-control', disabled: readOnly },
      React.createElement(Field, { param: label ? { ...param, label } : param, value, change: write }));
  }

  // Inline, the editor replaces the page's artwork only once it has drawn: after its fonts, what it asked to wait for
  // with `waitUntil` while mounting (such as a map's first tiles, at most a few seconds), and one painted frame.
  const holds: Promise<unknown>[] = [];
  let announced = false;
  const waitUntil = (until: Promise<unknown>) => { if (!announced && presentation === 'inline') holds.push(Promise.resolve(until).catch(() => undefined)); };
  const settled = () => presentation !== 'inline' ? Promise.resolve()
    : Promise.race([Promise.all([...holds, window.document.fonts.ready]), new Promise((resolve) => setTimeout(resolve, 4000))]).then(afterPaint);

  function Host() {
    const [values, setValues] = React.useState({ element: draft, spread: spreadDraft });
    const [files, setFiles] = React.useState(projectFiles);
    const [current, setContext] = React.useState(seen);
    React.useEffect(() => {
      update = setValues;
      updateFiles = setFiles;
      updateContext = setContext;
      // Effects run only once the component has mounted without throwing; the component's own effects ran before.
      // Mounted: the app sends the measured context now, so the editor can draw before it is announced ready.
      post({ type: 'editor-mounted' });
      void settled().then(() => { announced = true; if (!failed) post({ type: 'editor-ready' }); });
      return () => { update = undefined; updateFiles = undefined; updateContext = undefined; };
    }, []);
    // The context shows the saved book with this editor's draft applied, so a helper reading `context` agrees with
    // what the editor shows: a document editor's own document parameters, or an element editor's element values
    // (including the generated controls' draft) and the layout parameters it owns.
    const shown = React.useMemo(() => withEditorDraft(current, documentEditor ? { document: claimed(values.element) }
      : { element: elementId, values: values.element, spread: claimedSpread(values.spread) }), [current, values]);
    const context = React.useMemo(() => ({ files, importFile: readOnly ? undefined : (accept: string[], mode?: ImportMode) => importFile(accept, mode) }), [files]);
    return React.createElement(ProjectFilesContext.Provider, { value: context },
      React.createElement(EditorValues.Provider, { value: values },
        documentEditor
          // A document editor's `values` are only its own parameters; every other setting is read from `context`, so there
          // is one current copy of each. `format` and an element editor's `document` follow the context too.
          ? React.createElement(documentEditor.component, { values: claimed(values.element), set, context: shown, format: shown.format, readOnly, commit, cancel, presentation, waitUntil, Control, importFile })
          : React.createElement(element!.editor!.component, { values: values.element, set, spread: values.spread, setSpread, document: shown.document,
            format: shown.format, context: shown, readOnly, commit, cancel, presentation, waitUntil, Control, importFile })));
  }

  // Errors from the component's event handlers and async work do not reach React's error handling.
  window.addEventListener('error', (event) => {
    // Browsers report a benign layout notice through the same event.
    if (!event.error && /^ResizeObserver loop/.test(event.message)) return;
    fail(event.error ?? event.message);
  });
  window.addEventListener('unhandledrejection', (event) => fail(event.reason));
  editorFrameKeys(commit, cancel);
  if (presentation !== 'inline') new ResizeObserver(() => post({ type: 'editor-size', height: Math.ceil(root.getBoundingClientRect().height) })).observe(root);
  const react = createRoot(root, { onUncaughtError: fail, onCaughtError: fail });
  flushSync(() => react.render(React.createElement(Host)));
}

// Runs a layout family's picker. Its draft is one of the family's layout IDs; the frame reports it, its height, and
// commit or cancel to the app, which checks the choice and switches the layout. The frame changes nothing itself.
function renderLayoutPicker(root: HTMLElement, book: RenderProject, template: Template, spreadId: string, familyId: string,
  readOnly: boolean, page?: PageSide) {
  const sheet = book.project.spreads.find(({ id }) => id === spreadId);
  const spread = scopeSpread(sheet, page);
  const family = template.layoutFamilies && Object.hasOwn(template.layoutFamilies, familyId) ? template.layoutFamilies[familyId] : undefined;
  const picker = family?.picker;
  if (!spread || !family || !picker?.component) throw new Error('This layout family has no picker component.');
  const ids = familyLayouts(template.spreads, familyId);
  const variants = ids.map((id) => ({ id, label: template.spreads[id].label, variant: { ...template.spreads[id].variant } }));
  let document = resolveParams(template.parameters, book.project.params);
  const format = resolveFormat(template.format);
  root.className = 'if-editor if-layout-settings';
  let saved = sheet?.split && !page ? '' : spread.definition;
  let disabled = readOnly;

  // The draft lives outside React so choose() followed directly by commit() sends the newest choice.
  let draft = saved;
  let failed = false;
  const fail = (error: unknown) => {
    if (failed) return;
    failed = true;
    const reason = error instanceof Error ? error.message : String(error);
    post({ state: 'error', message: 'The picker stopped working: ' + reason });
  };
  const reported = new Set<string>();
  let update: (() => void) | undefined;
  const choose = (id: string) => {
    if (disabled || failed) return;
    if (typeof id !== 'string' || !ids.includes(id)) {
      // Reported once per value, like an unknown parameter in an element editor; the draft stays as it was.
      const name = String(id);
      if (!reported.has(name)) {
        reported.add(name);
        post({ type: 'editor-notice', message: 'The picker chose ' + name + ', which is not a layout of ' + family.label + '. It can choose ' + ids.join(', ') + '.' });
      }
      return;
    }
    draft = id;
    post({ type: 'editor-draft', values: { layout: draft } });
    update?.();
  };
  const find = (tags: VariantTags) => {
    const wanted = Object.entries(tags ?? {});
    return variants.find(({ variant }) => wanted.every(([key, value]) => Object.hasOwn(variant, key) && variant[key] === value))?.id;
  };
  const commit = () => { if (!failed && ids.includes(draft)) post({ type: 'editor-commit', values: { layout: draft } }); };
  const cancel = () => post({ type: 'editor-cancel' });
  window.addEventListener('message', (event) => {
    if (event.source !== parent || event.origin !== editorURL.slice(0, -1)) return;
    if (event.data?.type === 'layout-picker-state') {
      if (typeof event.data.saved !== 'string' || (event.data.saved !== '' && !Object.hasOwn(template.spreads, event.data.saved)) || typeof event.data.readOnly !== 'boolean') return;
      saved = event.data.saved;
      draft = saved;
      document = resolveParams(template.parameters, event.data.document ?? {});
      disabled = event.data.readOnly;
      update?.();
      return;
    }
    if (event.data?.type !== 'editor-flush') return;
    const request = event.data.request;
    if (typeof request !== 'number') return;
    try { (window.document.activeElement as HTMLElement | null)?.blur?.(); }
    catch (error) { fail(error); }
    if (!failed) post({ type: 'editor-flushed', request, values: { layout: draft } });
  });

  function Host() {
    const [, refresh] = React.useReducer((value: number) => value + 1, 0);
    React.useEffect(() => {
      update = refresh;
      post({ type: 'editor-ready' });
      return () => { update = undefined; };
    }, []);
    return React.createElement(picker!.component!, {
      variants, current: draft, saved, choose, find, document, format, readOnly: disabled, commit, cancel,
    });
  }

  window.addEventListener('error', (event) => {
    if (!event.error && /^ResizeObserver loop/.test(event.message)) return;
    fail(event.error ?? event.message);
  });
  window.addEventListener('unhandledrejection', (event) => fail(event.reason));
  editorFrameKeys(commit, cancel);
  new ResizeObserver(() => post({ type: 'editor-size', height: Math.ceil(root.getBoundingClientRect().height) })).observe(root);
  const react = createRoot(root, { onUncaughtError: fail, onCaughtError: fail });
  flushSync(() => react.render(React.createElement(Host)));
}

// The width of the Inspector's settings column, where a family's picker is shown.
const pickerWidth = 260;
type PickerTarget = Extract<ReturnType<typeof parsePreviewRequest>['target'], { picker: true }>;

/**
 * Draws a layout family's picker for check_book, as the settings show it, and optionally clicks the control named by
 * `choose` to report the variant the picker would switch to (API-008). It runs the template's own picker component, or
 * the app's controls for a picker with a `choice` or `choices` and no component, and saves nothing: `choose` only records the choice.
 */
async function renderPickerArtwork(book: RenderProject, template: Template, target: PickerTarget, width: number) {
  const sheet = book.project.spreads.find(({ id }) => id === target.spread);
  if (!sheet) throw new PreviewError('spread-not-found', 'Spread ' + target.spread + ' does not exist in this book.');
  if (target.page && !sheet.split) throw new PreviewError('preview-target-not-found', 'Spread ' + target.spread + ' is not shown as two pages; omit page.');
  const spread = scopeSpread(sheet, target.page);
  const shown = sheet.split && !target.page ? undefined : spread?.definition;
  const familyId = target.family ?? (shown ? template.spreads[shown]?.family : undefined);
  const families = Object.keys(template.layoutFamilies ?? {});
  if (!familyId || !template.layoutFamilies || !Object.hasOwn(template.layoutFamilies, familyId)) {
    throw new PreviewError('preview-target-not-found', (target.family ? 'The template has no layout family ' + target.family + '.'
      : 'Spread ' + target.spread + (target.page ? ' (' + target.page + ' page)' : '') + ' does not show a layout of a family; name one with family.') +
      (families.length ? ' Families: ' + families.join(', ') + '.' : ' The template declares no layout families.'));
  }
  const family = template.layoutFamilies[familyId];
  const ids = familyLayouts(template.spreads, familyId);
  if (!family.picker) throw new PreviewError('preview-target-not-found', 'The layout family ' + familyId + ' has no picker: the sidebar shows each of its layouts.');
  if (target.current !== undefined && !ids.includes(target.current)) {
    throw new PreviewError('preview-target-not-found', target.current + ' is not a layout of ' + family.label + '. Its layouts: ' + ids.join(', ') + '.');
  }
  const variants = ids.map((id) => ({ id, label: template.spreads[id].label, variant: { ...template.spreads[id].variant } }));
  const saved = target.current ?? (shown && ids.includes(shown) ? shown : ids[0]);
  const notices: string[] = [];
  let draft = saved;
  let refresh: (() => void) | undefined;
  const choose = (id: string) => {
    if (typeof id !== 'string' || !ids.includes(id)) {
      notices.push('The picker chose ' + String(id) + ', which is not a layout of ' + family.label + '. It can choose ' + ids.join(', ') + '.');
      return;
    }
    draft = id;
    refresh?.();
  };
  const find = (tags: VariantTags) => {
    const wanted = Object.entries(tags ?? {});
    return variants.find(({ variant }) => wanted.every(([key, value]) => Object.hasOwn(variant, key) && variant[key] === value))?.id;
  };
  const document = resolveParams(template.parameters, book.project.params);
  const format = resolveFormat(template.format);
  const frame = window.document.createElement('div');
  frame.className = 'if-editor if-layout-settings if-picker-preview';
  Object.assign(frame.style, { position: 'fixed', left: '0', top: '0', zIndex: '2147483646', boxSizing: 'border-box',
    width: width + 'px', padding: '8px', background: '#f5f5f5', colorScheme: 'only light' });
  window.document.body.append(frame);
  const failures: unknown[] = [];
  function Host() {
    const [, update] = React.useReducer((value: number) => value + 1, 0);
    React.useEffect(() => { refresh = update; return () => { refresh = undefined; }; }, []);
    // A component is what this app draws, over any axes beside it that are the fallback of a host without picker components.
    if (!family.picker!.component) {
      const choice = family.picker!.choice;
      if (choice) {
        const options = ids.map((id) => ({ value: id, label: choice.options[String(template.spreads[id].variant?.[choice.tag])] ?? id }));
        return React.createElement(Choice<string>, { label: family.picker!.label ?? family.label, hideLabel: true, value: draft, options, onChange: choose });
      }
      // `choices`: one control per axis, labelled, as the settings draw them.
      return React.createElement('div', null, family.picker!.choices!.map((axis) => {
        const { options, shown } = axisOptions(template.spreads, familyId!, draft, axis, family.picker!.choices);
        return React.createElement(Choice<string>, { key: axis.tag, label: axis.label, value: shown, options, onChange: choose });
      }));
    }
    return React.createElement(family.picker!.component!, {
      variants, current: draft, saved, choose, find, document, format, readOnly: false, commit: () => {}, cancel: () => {},
    });
  }
  const react = createRoot(frame, { onUncaughtError: (error) => failures.push(error), onCaughtError: (error) => failures.push(error) });
  flushSync(() => react.render(React.createElement(Host)));
  const failed = () => {
    if (!failures.length) return;
    const error = failures[0];
    throw new PreviewError('render-failed', 'The picker of ' + family.label + ' failed: ' + (error instanceof Error ? error.message : String(error)));
  };
  failed();
  let chosen: string | undefined;
  if (target.choose !== undefined) {
    const name = (node: Element) => (node.getAttribute('aria-label') ?? node.getAttribute('title') ?? (node as HTMLElement).innerText ?? node.textContent ?? '').trim();
    const controls = [...frame.querySelectorAll('button, [role="radio"], [role="option"], [role="tab"], [role="button"], [role="checkbox"], [role="switch"], input, label')];
    const wanted = target.choose.trim().toLowerCase();
    const control = controls.find((node) => name(node).toLowerCase() === wanted);
    if (!control) {
      const names = [...new Set(controls.map(name).filter(Boolean))];
      throw new PreviewError('preview-target-not-found', 'The picker has no control labelled ' + target.choose + '.' +
        (names.length ? ' Its controls: ' + names.join(', ') + '.' : ''));
    }
    if ((control as HTMLButtonElement).disabled || control.getAttribute('aria-disabled') === 'true') {
      notices.push('The control ' + target.choose + ' is disabled, so clicking it changes nothing.');
    } else {
      const before = draft;
      flushSync(() => (control as HTMLElement).click());
      failed();
      chosen = draft;
      if (draft === before && !notices.length) notices.push('Clicking ' + target.choose + ' kept ' + draft + '.');
    }
  }
  // Let the picker settle, such as a layout effect that measures itself, before measuring and capturing it.
  await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  failed();
  const height = Math.max(1, Math.ceil(frame.getBoundingClientRect().height));
  frame.style.height = height + 'px';
  const metadata: PickerPreviewMetadata = { kind: 'picker', width, height, spread: sheet.id, ...(target.page ? { page: target.page } : {}),
    family: familyId, picker: family.picker.component ? 'component' : family.picker.choice ? 'choice' : 'choices', variants, current: saved,
    ...(chosen !== undefined ? { chosen } : {}), ...(notices.length ? { notices } : {}) };
  return { frame, metadata };
}

function coverArtworkPreview(root: HTMLElement, sheet: HTMLElement, cover: Exclude<CoverResolution, { status: 'unavailable' }>,
  artwork: ReturnType<typeof parsePreviewRequest>, query: URLSearchParams) {
  const { target, bounds, guides, labels, maxEdge } = artwork;
  const { geometry } = cover;
  const relative = (rect: Rect) => ({ ...rect, x: rect.x - geometry.sheet.x, y: rect.y - geometry.sheet.y });
  let crop = relative(bounds === 'trim' ? geometry.trim : geometry.sheet);
  let detail: CoverPreviewMetadata['detail'];
  if ('cover' in target && (target.box || target.element)) {
    const owner = target.box ? { box: target.box } : { element: target.element! };
    const node = findDeclared(sheet, owner)[0]?.node;
    if (!node) throw new PreviewError('preview-target-not-found', 'The requested box or element is not drawn on the cover.');
    const rect = measuredBounds(node, sheet, { spreadWidth: geometry.sheet.width });
    const padding = target.paddingMm ?? 2;
    const x = Math.max(crop.x, rect.x - padding), y = Math.max(crop.y, rect.y - padding);
    const width = Math.min(crop.x + crop.width, rect.x + rect.width + padding) - x;
    const height = Math.min(crop.y + crop.height, rect.y + rect.height + padding) - y;
    if (width <= 0 || height <= 0) throw new PreviewError('preview-target-not-found', 'The requested cover artwork has no visible area.');
    crop = { x, y, width, height };
    detail = { ...owner, xMm: x, yMm: y };
  }
  if (guides || labels) {
    const add = annotationLayer(sheet);
    if (guides) {
      add(relative(geometry.trim), { border: '0.3mm solid #e6007e' });
      for (const area of Object.values(geometry.safe)) if (area) add(relative(area), { border: '0.3mm dashed #00a3e0' });
      for (const x of geometry.folds) add(relative({ x, y: geometry.sheet.y, width: .2, height: geometry.sheet.height }), { background: '#e6007e' });
    }
    if (labels) for (const node of declaredNodes(sheet)) {
      add(measuredBounds(node.node, sheet, { spreadWidth: geometry.sheet.width }), { border: '0.35mm solid #ff6a00' }, declaredName(node));
    }
  }
  const scale = maxEdge / Math.max(crop.width, crop.height);
  const width = Math.max(1, Math.round(crop.width * scale)), height = Math.max(1, Math.round(crop.height * scale));
  const frame = croppedSheet(sheet, { x: crop.x, y: crop.y, widthMm: crop.width, heightMm: crop.height }, { width, height });
  const marker = query.get('sentinel');
  const sentinel = marker && parseSentinel(marker);
  if (sentinel) {
    frame.dataset.previewArtwork = marker;
    paintSentinel(sentinel, height);
  }
  hideArtworkSource(root);
  document.body.append(frame);
  const metadata: CoverPreviewMetadata = { cover: true, width, height, widthMm: crop.width, heightMm: crop.height, bounds,
    interiorPages: cover.interiorPages, ...(cover.status === 'provisional' ? { previewPages: cover.previewPages } : {}),
    ...(detail ? { detail } : {}), ...(guides ? { guides: true } : {}), ...(labels ? { labels: true } : {}) };
  window.imageflowPreview = { state: 'ready', metadata };
}

const unavailableSuggestion = (state: SourceStatus | undefined) => state?.away ? awaySuggestion(state.away)
  : state?.previewOnly ? 'Export a proof, or copy the photo into the book on a Mac that can read its original.'
  : state?.state === 'offline' ? 'Retry after opening the photo’s source app or reconnecting its server.' : 'Locate the original or retry after reconnecting its location.';

// The cover's size for the book's interior page count, or for a fixture's; undefined when the format has no cover.
function coverOf(book: RenderProject, template: ReturnType<typeof chooseFormat>, sequence: ReturnType<typeof pageSequence>) {
  const formats = template.coverFormats;
  const coverFormat = !template.unknownChoice && formats && Object.hasOwn(formats, template.formatId) ? formats[template.formatId] : undefined;
  const interiorPages = book.fixture?.coverPages ?? sequence.count;
  const cover = resolveCover({ interior: template.format, cover: coverFormat }, interiorPages);
  return cover.status === 'unavailable' ? undefined : { cover, interiorPages };
}
function bookCover(book: RenderProject, template: ReturnType<typeof chooseFormat>, sequence: ReturnType<typeof pageSequence>) {
  const found = coverOf(book, template, sequence);
  if (!found) throw new PreviewError('cover-unavailable', 'This format does not have an exterior cover.');
  return found;
}
const coverLocation = { cover: true as const, where: 'Cover' };

// What the cover's state says before it is drawn: an interior page count its spine has no size for yet, and a missing
// layout. Printing the cover refuses both (API-023).
function coverPlanFindings(book: RenderProject, covers: Template, { cover }: ReturnType<typeof bookCover>,
  sequence: ReturnType<typeof pageSequence>, printing: boolean) {
  const interior = coverSequenceFindings({ ...sequence, issues: book.fixture?.coverPages === undefined ? sequence.issues : [] },
    { provisionalPages: cover.status === 'provisional' ? cover.previewPages : undefined, printing });
  const state = book.project.cover;
  const errors = [...interior.errors], warnings = [...interior.warnings];
  if (!state || !Object.hasOwn(covers.spreads, state.definition)) {
    errors.push({ message: 'Choose a cover layout for this format.', code: 'cover-layout-unavailable', ...coverLocation });
  }
  return { errors, warnings };
}

// The cover's Markdown boxes as drawn, by box ID and `id#n` for further rectangles, as validateSpread finds them. For a
// render that draws the cover without checking it, such as the thumbnails.
function coverTextBoxes(container: HTMLElement) {
  const boxes = new Map<string, HTMLElement>();
  for (const node of container.querySelectorAll<HTMLElement>('[data-box][data-box-type="markdown"]')) boxes.set(node.dataset.box!, node);
  for (const node of container.querySelectorAll<HTMLElement>('[data-box-rect]')) boxes.set(node.dataset.boxRect + '#' + node.dataset.rect, node);
  return boxes;
}

// Flows each text on the cover into its box. A cover box is a chain of its own (textAssignments): its text starts there
// and what does not fit is a `text-overflow` finding. A box the layout does not draw is left to the declaration checks.
// A standalone capture that discards findings passes `diagnostics = false` on to `flowText`.
function flowCoverTexts(covers: Template, book: RenderProject, texts: readonly TextTarget[], boxes: Map<string, HTMLElement>, errors: Issue[], warnings: Issue[],
  diagnostics = true) {
  const located = (_spread: string, text: string): Issue => ({ message: text, ...coverLocation });
  for (const target of texts) if (boxes.has(target.box)) flowText(covers, book, target.source, [target], () => boxes, located, errors, warnings, diagnostics);
}

// What the drawn cover shows, with the checks of a drawn spread: its declaration, sources and files, and its text, with
// each panel's safe area and the fold avoidance areas outside them.
// Its texts are flowed here, once the declaration checks have found its boxes, and before the text checks measure them.
function coverSheetFindings(book: RenderProject, covers: Template, { cover }: ReturnType<typeof bookCover>, container: HTMLElement,
  photos: { pending: (id: string) => boolean; resolution: PhotoResolution }, texts: readonly TextTarget[]) {
  const errors: Issue[] = [], warnings: Issue[] = [];
  const state = coverSheet(book.project.cover);
  const layout = state && Object.hasOwn(covers.spreads, state.definition) ? covers.spreads[state.definition] : undefined;
  if (!state || !layout) return { errors, warnings };
  const { geometry } = cover;
  const { sheet, boxes } = validateSpread(container, state, covers, { spreadWidth: geometry.sheet.width, resolution: geometry.output.resolution }, 'Cover',
    warnings, errors, photos, coverLocation);
  flowCoverTexts(covers, book, texts, boxes, errors, warnings);
  const found = layoutStateFindings(book, layout, state, coverLocation, 'on the cover');
  errors.push(...found.errors);
  warnings.push(...found.warnings);
  const fromBleed = (area: Rect) => ({ ...area, x: area.x - geometry.sheet.x, y: area.y - geometry.sheet.y });
  const regions = (Object.entries(geometry.regions) as [keyof typeof geometry.regions, Rect][]).map(([key, region]) => {
    const safe = geometry.safe[key];
    return { end: region.x + region.width - geometry.sheet.x, safe: fromBleed(safe ?? {
      x: region.x + region.width / 2, y: region.y + region.height / 2, width: 0, height: 0,
    }) };
  });
  warnings.push(...sheetTextFindings(sheet, geometry.sheet.width, geometry.output.minTextSize && toMillimeters(geometry.output.minTextSize),
    (x) => (regions.find(({ end }) => x < end) ?? regions.at(-1)!).safe, coverLocation, geometry.avoid.map(fromBleed)));
  return { errors, warnings };
}

// The Inspector's layout previews of the cover: the cover in each cover layout of the format, as `renderLayouts` shows
// a spread in each of its layouts. Switching a cover's layout keeps its content by ID, so each preview is the cover's
// own state with that layout.
async function renderCoverLayouts(root: HTMLElement, book: RenderProject, template: ReturnType<typeof chooseFormat>, info: TemplateInfo,
  sequence: ReturnType<typeof pageSequence>, shared?: SharedPanelRender) {
  const { cover, interiorPages } = bookCover(book, template, sequence);
  const covers = coverTemplate(template);
  const state = book.project.cover ?? { definition: '', params: {}, boxes: {}, elements: {} };
  book.view = frameView('layouts');
  root.className = 'if-preview';
  // The reused panel window configured its pictures once for every batch; cover settings would stay for the spreads after.
  if (!shared) configureRenderedImages({ ...printPictures('preview'), pixelRatio: 0.5, previewCache: location.pathname + '/picture/' });
  configureRenderedImages({ pictureScopes: book.template.pictureScopes, templateHash: book.template.hash, standIns: true });
  const index = shared?.index ?? bookIndex(book, template, sequence);
  // Each preview places the cover's texts as that layout would: a text kept for another layout shows in its box there.
  const candidates = Object.keys(covers.spreads).map((definition) =>
    ({ definition, texts: textAssignments({ ...book, project: { ...book.project, cover: { ...state, definition } } }, template) }));
  let localError: unknown;
  const react = shared?.react ?? createRoot(root, { onUncaughtError: (error) => { localError = error; } });
  const renderError = () => shared ? shared.getError() : localError;
  flushSync(() => react.render(<>{candidates.map(({ definition, texts }) =>
    <div className="if-spread-container" data-layout-units={2} data-span="spread" data-spread={definition} data-layout={definition} key={definition}
      data-current-layout={definition === state.definition ? '' : undefined}>
      <CoverSheet book={book} template={covers} cover={{ ...state, definition }} geometry={cover.geometry} interiorPages={interiorPages} index={index} positions={texts.positions} />
    </div>)}</>));
  if (renderError()) throw renderError();
  await settle(decodable(root));
  if (shared && !shared.current()) return;
  // As the spreads' previews do (renderLayouts), each flows its texts; a preview has nowhere to report what it finds.
  const containers = root.querySelectorAll<HTMLElement>('.if-spread-container');
  candidates.forEach(({ texts }, n) => flowCoverTexts(covers, book, texts.cover, coverTextBoxes(containers[n]), [], []));
  const sheets = [...root.querySelectorAll<HTMLElement>('.if-spread-container')].map((container) =>
    ({ spread: container.dataset.spread!, sheet: container.querySelector<HTMLElement>('.if-cover-sheet')! }));
  layoutBook(root, sheets, 'layouts', { ...resolveFormat(template.format), spreadWidth: cover.geometry.sheet.width });
  await finishLayoutPreviews(root, shared?.query, shared?.stopped);
  if (shared && !shared.current()) return;
  publish({ state: 'ready', template: info, pages: sequence.count, units: [], errors: [], warnings: [], flow: {}, anchors: index.anchors });
}

async function renderPhysicalCover(root: HTMLElement, book: RenderProject, template: ReturnType<typeof chooseFormat>,
  info: TemplateInfo, sequence: ReturnType<typeof pageSequence>, query: URLSearchParams, renderIssues: () => string[]) {
  const { cover, interiorPages } = bookCover(book, template, sequence);
  // The cover is a layout instance like a spread: drawn, checked and edited by the same code, with the cover's layouts.
  const covers = coverTemplate(template);
  const state = coverSheet(book.project.cover);
  const layout = state && Object.hasOwn(covers.spreads, state.definition) ? covers.spreads[state.definition] : undefined;
  const { geometry } = cover;
  const edit = book.mode === 'edit';
  const location = coverLocation;
  const issue = (message: string, code: string, box?: string): Issue => ({ message, code, ...location, box });
  const printing = !edit && query.get('view') === 'cover';
  // The cover's sheet of a design proof (F-061): drawn like the proof's spreads, from screen renditions, and laid out on
  // an A4 sheet of its own. Like the proof, it shows the cover as it is, provisional spine and missing layout included.
  const proof = book.mode === 'export' && query.get('view') === 'cover-proof'
    ? { title: query.get('title') ?? '', date: query.get('date') ?? '', ...coverProofLayout(geometry.trim) } : undefined;
  // A growing interior is a warning on the cover until the cover is printed (API-023).
  const { errors, warnings } = coverPlanFindings(book, covers, { cover, interiorPages }, sequence, printing);
  const artwork = query.get('view') === 'cover-artwork' ? parsePreviewRequest(JSON.parse(query.get('request') ?? 'null')) : undefined;
  const inspect = query.has('inspect') ? inspectionSchema.parse(JSON.parse(query.get('inspect')!)) : undefined;
  if (printing && errors.length) throw new Error(errors[0].message);
  if (!layout && (artwork || inspect)) throw new PreviewError('preview-target-not-found', 'Choose a cover layout before requesting its artwork.');

  // The editor's canvas draws the cover in the book view (startRender). Here the inline text editor's frame draws it as
  // the canvas does and then shows only the text being typed; the presentation fits the cover to its frame.
  const textEditor = edit && query.get('view') === 'inline-text';
  // The proof's sheet is appended to the body and printed over several pages' height; the cover root clips its document.
  root.className = textEditor ? 'if-preview' : proof ? '' : 'if-cover-root';
  if (edit && !textEditor) {
    // Only the presentation asks for the cover on its own in an editing session (Presentation.tsx). It renders the cover
    // as its spreads (startRender, `present`): as exported, so templates see the same ctx.mode and ctx.view on both,
    // and without editing scaffolding, such as the placeholders of empty boxes and texts.
    book.mode = 'export';
    root.classList.add('if-preview');
    const fit = () => {
      root.style.transform = 'scale(' + Math.min(innerWidth / (geometry.sheet.width * 96 / 25.4), innerHeight / (geometry.sheet.height * 96 / 25.4)) + ')';
    };
    fit();
    window.addEventListener('resize', fit);
  } else if (printing) {
    const style = document.createElement('style');
    style.textContent = '@page { size: ' + cssMM(geometry.sheet.width) + ' ' + cssMM(geometry.sheet.height) + '; margin: 0; }';
    document.head.append(style);
  }
  if (proof) {
    // As in the proof of the spreads: photos as wide as they show on the sheet, pictures at the editor's pixel ratios.
    book.proofScale = proof.scale;
    for (const photo of Object.values(book.photos)) {
      photo.src = presentationPhotoSource(photo.src.replace('/photo/', '/proof-photo/'), proofPhotoPixels(geometry.sheet.width, proof.scale), false);
    }
  }
  const standalone = book.pictureCache === false;
  configureRenderedImages(edit ? { ...printPictures('preview'),
    pixelRatio: standalone ? presentationPicturePixelRatio({ width: innerWidth, height: innerHeight }, geometry.sheet, window.devicePixelRatio || 1) : Math.min(window.devicePixelRatio || 1, 2),
    concurrency: standalone ? 1 : 2 }
    : proof ? { mode: 'preview', pixelRatio: proofPixelRatio(proof.scale), concurrency: 3, timeoutMs: pictureTimeoutMs.preview,
      previewCache: window.location.pathname + '/picture/', wallClock: true }
    : printPictures(printing ? 'export' : artwork ? 'preview' : 'check', geometry.output.resolution?.target));
  // Each template file's picture scope, as for the spreads: the proof's cover then finds the pictures the editor drew.
  configureRenderedImages({ pictureScopes: book.template.pictureScopes, templateHash: book.template.hash });
  // The cover reads the book as the spreads do (ctx.book): its anchors, credits, texts and spreads.
  const lookups = new Map<string, AnchorLookup>();
  const layoutTimes = !edit && !printing && !proof ? measureLayouts() : undefined;
  const index = { ...bookIndex(book, template, sequence), lookups };
  const texts = textAssignments(book, template);
  let renderError: unknown;
  const reactRoot = createRoot(root, { onUncaughtError: (error) => { renderError = error; } });
  flushSync(() => reactRoot.render(<div className="if-spread-container" data-spread={coverInstance} data-layout={state?.definition}>
    <CoverSheet book={book} template={covers} cover={book.project.cover} geometry={geometry} interiorPages={interiorPages} index={index} positions={texts.positions} />
  </div>));
  if (renderError) throw renderError;
  const container = root.querySelector<HTMLElement>('.if-spread-container')!;
  const sheet = container.querySelector<HTMLElement>('.if-cover-sheet')!;
  if (textEditor) {
    await document.fonts.ready;
    coverTextEditor(root, book, info, query);
    return;
  }
  const photoResolution = newResolution(geometry.output.resolution?.min);
  // Wait for asynchronous artwork before printing or giving an agent a proof.
  if (!edit) {
    const images = await settleRenderedImages();
    errors.push(...images.map(({ message, element }) => ({ ...issue(message, 'rendered-image-failed'), element })));
    const photos = decodable(sheet);
    const decoded = await settle(photos);
    for (const [index, result] of decoded.entries()) {
      if (result.status === 'rejected') errors.push(issue('A cover image could not be decoded.', 'photo-decode-failed', ownerOf(pictureSource.get(photos[index]) ?? photos[index]).box));
    }
    errors.push(...currentPhotoRenderFailures().map(({ message, box }) => issue(message, 'photo-render-failed', box)));
    for (const font of fontFailures()) errors.push(issue('Font ' + font + ' could not be loaded; text using it renders with a fallback font.', 'font-load-failed'));
  }
  if (edit) await settle(decodable(sheet));
  for (const { anchor, found } of lookups.values()) {
    warnings.push({ ...issue(found ? found + ' spreads declare anchor ' + anchor + '; the cover uses the first.' : 'No spread declares anchor ' + anchor + '.',
      found ? 'anchor-ambiguous' : 'anchor-missing'), details: { anchor, ...(found ? { declared: found } : {}) } });
  }
  if (layoutTimes) warnings.push(...slowLayoutWarnings(layoutTimes.values(), (_spread, message) => ({ message, ...location })));
  const drawn = coverSheetFindings(book, covers, { cover, interiorPages }, container,
    { pending: (id) => !!book.sources?.['photo:' + id]?.pending, resolution: photoResolution }, texts.cover);
  errors.push(...drawn.errors);
  warnings.push(...drawn.warnings);
  // After the flow, so impure calls inside a cover text's composition are included.
  if (!edit) errors.push(...renderIssues().map((message) => issue(message, 'render-impure')));
  let inspection: ElementInspection | undefined;
  if (inspect && layout && state) {
    const nodes = (inspect.box ? findDeclared(sheet, { box: inspect.box }) : inspect.element ? findDeclared(sheet, { element: inspect.element })
      : declaredNodes(sheet)).filter(({ kind, id }) => Object.hasOwn(kind === 'box' ? layout.boxes : layout.elements, id));
    if ((inspect.box || inspect.element) && !nodes.length) throw new PreviewError('preview-target-not-found', 'The requested box or element is not drawn on the cover.');
    const items: ElementMeasurement[] = nodes.slice(inspect.offset, inspect.offset + inspect.limit).map(({ node, kind, id }) => {
      const box = kind === 'box';
      const parameters = (box ? layout.boxes[id] : layout.elements[id]).parameters;
      const prefix = (box ? 'boxes.' : 'elements.') + id + '.';
      // A cover box is a photo box or a Markdown box (cover-text), measured as a spread's is (inspectElements).
      const type = box ? layout.boxes[id].type as 'photo' | 'markdown' : 'element';
      const source = box ? state.boxes[id]?.photo ?? state.boxes[id]?.text : undefined;
      const photo = type === 'photo' ? state.boxes[id]?.photo : undefined;
      return { cover: true, id, kind: type, boundsMm: measuredBounds(node, sheet, { spreadWidth: geometry.sheet.width }),
        typography: typographyOf(node), upright: upright(node, sheet), editPaths: Object.keys(parameters).map((key) => prefix + key),
        ...(source ? { source } : {}),
        ...(photo ? { print: renderedPrint(node.dataset.ppi, book.photos[photo], placementIn(state.boxes[id], state.definition), ownSizeMm(node)) } : {}) };
    });
    inspection = { cover: true, coordinateSpace: 'sheet-bleed-mm', items, total: nodes.length,
      nextOffset: inspect.offset + items.length < nodes.length ? inspect.offset + items.length : null };
  }
  if (artwork) coverArtworkPreview(root, sheet, cover, artwork, query);
  if (proof) {
    makeCoverProofPage(root, sheet, geometry, errors, proof);
    await Promise.allSettled([...document.querySelectorAll<HTMLElement>('.if-proof-page')].flatMap((page) => decodable(page)).map((img) => img.decode()));
  }
  publish({ state: 'ready', template: info, pages: interiorPages, units: [], errors, warnings: withoutReported(warnings, errors), flow: {}, anchors: [], cover, photoResolution,
    ...(inspection ? { inspection } : {}) });
}

// The inline text editor's frame for a text on the cover: as for a spread (startRender), with the cover's layouts.
function coverTextEditor(root: HTMLElement, book: RenderProject, info: TemplateInfo, query: URLSearchParams) {
  const cover = coverSheet(book.project.cover);
  const layouts = coverTemplate(info);
  const occurrence = Number(query.get('occurrence')) || 0;
  const box = query.get('caption');
  if (box !== null) {
    const node = [...root.querySelectorAll<HTMLElement>(markedNodes)].filter((node) => !markedEdits(node).length && pageOf(node) === undefined)[occurrence];
    const photo = cover && Object.hasOwn(cover.boxes, box) ? cover.boxes[box].photo : undefined;
    if (!cover || node?.dataset.caption !== box || !photo || !book.photos[photo] || query.has('readonly')) {
      throw new Error('This caption is not available for inline editing. Use Edit Caption….');
    }
    inlineTextFrame(root, node, captionParameter, book.photos[photo].caption ?? '', post, editorURL.slice(0, -1), captionKey);
    return;
  }
  const path = query.get('parameter') ?? '';
  const field = cover && resolveEditPath(layouts, cover.definition, path);
  const node = [...root.querySelectorAll<HTMLElement>('[data-edit]')].filter((node) => node.dataset.edit === path && pageOf(node) === undefined)[occurrence];
  if (!cover || !node?.hasAttribute('data-inline-text') || field?.param.type !== 'string' || query.has('readonly') || textEditorOwner(layouts, cover.definition, path)) {
    throw new Error('This text is not available for inline editing. Use its parameter control.');
  }
  inlineTextFrame(root, node, field.param, String(readEdit(book.project, cover, field)), post, editorURL.slice(0, -1));
}

export async function startRender(root: HTMLElement) {
  resetRenderReady();
  resetTemplateReady();
  let info: TemplateInfo | undefined;
  // Profiling builds time each step of a render as imageflow.render.<step>, from the end of the previous step.
  let stepStart = performance.now();
  const step = (name: string) => {
    if (!import.meta.env.IMAGEFLOW_PROFILE) return;
    const now = performance.now();
    performance.measure('imageflow.render.' + name, { start: stepStart, end: now });
    stepStart = now;
  };
  // The editor reports which part of the book frame is on screen, and how many grid columns the book view uses (0 for
  // one column). Listen before anything slow happens and ask once, because the editor's first report may otherwise
  // arrive before this script runs.
  let onScreen: Viewport | undefined;
  let onScreenChange: (() => void) | undefined;
  let grid: GridRequest = { columns: 0 };
  let setGrid: ((grid: GridRequest) => void) | undefined;
  window.addEventListener('message', (event) => {
    if (event.origin !== editorURL.slice(0, -1) || event.data?.type !== 'viewport') return;
    const { top, bottom, left, right } = event.data;
    const near = Array.isArray(event.data.spreads) && event.data.spreads.every((id: unknown) => typeof id === 'string') ? new Set<string>(event.data.spreads) : undefined;
    onScreen = { top: Number(top), bottom: Number(bottom), left: Number(left ?? 0), right: Number(right ?? innerWidth), spreads: near };
    const requested = { columns: Math.max(0, Math.min(8, Math.floor(Number(event.data.columns) || 0))) };
    if (requested.columns !== grid.columns) {
      grid = requested;
      setGrid?.(grid);
    }
    onScreenChange?.();
  });
  if (window.parent !== window) post({ type: 'viewport-request' });
  // The app shows a progress cursor while it waits for an update, here too, whatever cursor the template sets.
  window.addEventListener('message', (event) => {
    if (event.origin === editorURL.slice(0, -1) && event.data?.type === 'busy') document.documentElement.classList.toggle('if-busy', !!event.data.busy);
    if (event.origin === editorURL.slice(0, -1) && event.data?.type === 'retiring') document.documentElement.classList.toggle('if-retiring', !!event.data.retiring);
  });
  try {
    const response = await fetch(location.pathname + '/data');
    if (!response.ok) throw new Error('Could not load the book. Reload and try again.');
    let book: RenderProject = await response.json();
    // For the native app, whose Book check is this page alone; the Electron app makes the report itself (desktop/check.ts).
    if (new URLSearchParams(location.search).get('view') === 'check') {
      window.imageflowCheckReport = async (found) => {
        const status = window.imageflowRenderStatus;
        if (!status) return undefined;
        // Where a layout threw, from the bundle's source map: read only when there is something to find.
        const map = status.state === 'error' ? await fetch(book.template.script + '.map').then((answer) => answer.ok ? answer.text() : undefined, () => undefined) : undefined;
        const locate = map ? templateLocator(map) : undefined;
        return { ...checkReport(status, book, locate), panel: statusPanel(book, status, locate, found, (id, contents) => excerpt(contents, textDialect(book.project.texts, id)).heading) };
      };
    }
    // Likewise for its export: called once before the page is printed.
    if (book.mode === 'export') {
      window.imageflowPreparePrint = async () => {
        const status = window.imageflowRenderStatus;
        if (status?.state !== 'ready') throw new Error(status?.message ?? 'The book is not drawn yet.');
        const surface = new URLSearchParams(location.search).get('view') === 'cover' ? 'cover' : undefined;
        const plan = printPlan(status, surface);
        await markUnavailable(plan, surface);
        return plan;
      };
    }
    step('data');
    performance.mark('tiles.data');
    document.title = book.project.title;
    const base = document.createElement('base');
    base.href = new URL('./', book.template.script).href;
    document.head.append(base);
    setTemplateAssets(book.template.assets);
    setTemplateFonts(book.template.fonts);
    setTemplateFiles(book.files);
    // The host's capabilities: all of them, less the surfaces the book's data says the host lacks (ADR 0016).
    const host = book.without?.length ? capabilitiesFor({ without: book.without }) : capabilities;
    Object.assign(globalThis, { ImageFlowRuntime: host === capabilities ? runtime : { ...runtime, capabilities: host }, ImageFlowReact: React, ImageFlowJSX: jsx });
    // Book check, export and artwork frames record impure calls from template code, including at module load.
    const guards = book.mode === 'edit' ? undefined : installPurityGuards(window as unknown as Record<string, unknown>,
      new URL(book.template.script, location.href).pathname, undefined, renderingImages);
    const [module] = await Promise.all([import(/* @vite-ignore */ book.template.script), loadStyles(book.template.css), laidOut()]);
    // The project's format choice is resolved first; everything below works with that one format.
    // `spreads` may be a builder function when the template was exported without defineTemplate.
    const exported = normalizeTemplate(module.default);
    // A template for a later ImageFlow says only that: checked against contract 1 it would also report what it declares
    // that contract 1 does not know.
    const unsupported = unsupportedTemplate(exported, host);
    if (unsupported) throw new DeclarationError(unsupported.message, [unsupported]);
    const declaration = declarationWarnings(exported, templateSchema as unknown as Schema, host);
    const declared = templateSchema.safeParse(exported);
    // A field under its name from before 1.0.0, or a feature removed before it, stops the load with its replacement,
    // also where the schema would ignore it; so does a photo set on the cover, with what to declare there instead.
    const retired = [...renamedFields(exported), ...removedFeatures(exported), ...coverPhotoSets(exported)];
    if (!declared.success || retired.length) {
      // A misspelt property often causes the schema error, such as `lable` leaving `label` missing: name it too.
      const issues = loadIssues(retired,
        (declared.error?.issues ?? []).map((issue) => ({ path: issue.path.join('.'), message: issue.message })), declaration);
      const [first] = issues;
      throw new DeclarationError('Template' + (first.path ? ' → ' + first.path.split('.').join(' → ') : '') + ': ' + first.message, issues);
    }
    const declaredData = declared.data;
    const template = chooseFormat(declaredData, book.project.format);
    // Every view of the book, from the editor to export, sets its text in the template's language (API-024).
    document.documentElement.lang = template.language ?? 'en';
    // Known before the ID check, so a failed load still reports the declared ID (the template library reads it).
    info = templateInfo(template);
    // A book whose format offers an exterior cover always has one (withDefaultCover): every revision the frame reads is
    // completed here, before anything draws, checks or places content on the cover, so a book saved without one shows it.
    const completeCover = (next: RenderProject) => {
      const completed = withDefaultCover(next.project, info!);
      if (!next.project.cover && completed.cover) next.coverUnsaved = true;
      next.project = completed;
    };
    completeCover(book);
    // A fork may take an ID of its own and name the template the book was made from as `basedOn` (API-003).
    if (template.id !== book.project.template.id && template.basedOn?.id !== book.project.template.id) {
      throw new DeclarationError('The template ID does not match project.json.', [{ path: 'id',
        message: 'The template declares ID ' + template.id + ', but project.json uses ' + book.project.template.id + '.' }]);
    }
    const format = resolveFormat(template.format);
    const query = new URLSearchParams(location.search);
    step('template');
    performance.mark('tiles.template');
    // The editor's panels need only the template's declarations (layout names, settings), not the rendered book: its
    // book view tells them now, so they fill in while the spreads still render.
    window.imageflowTemplate = info;
    resolveTemplateReady?.(info);
    resolveTemplateReady = undefined;
    if (book.mode === 'edit' && query.get('view') === 'book' && window.parent !== window) post({ type: 'template', template: info });
    // The native app's document service may not run template code itself (#538). It loads this view as a page of its
    // own, takes the declarations above, and asks here for the sheet names of each revision of the book; nothing is
    // drawn. The editor never opens it.
    if (book.mode === 'edit' && query.get('view') === 'declarations' && window.parent === window) {
      window.imageflowDefaultFormat = defaultFormatId(declaredData);
      let last: RenderProject | undefined;
      window.imageflowSheetTitles = (revision) => {
        // Sent with the project alone, the book is otherwise as it was last sent whole.
        if ('photos' in revision) last = revision;
        else if (!last) throw new Error('This page was never sent the whole book.');
        const next = { ...last, project: revision.project };
        completeCover(next);
        setTemplateFiles(next.files);
        const sequence = pageSequence(next.project.spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format);
        const { positions } = textAssignments(next, template);
        return pageTitles(next, template, sequence, { ...bookIndex(next, template, sequence), lookups: new Map() }, positions);
      };
      return;
    }
    if (book.mode === 'edit') {
      const focus = () => post({ type: 'editor-focus', text: document.activeElement instanceof HTMLElement &&
        (document.activeElement.isContentEditable || document.activeElement.matches('textarea, input:not([type="checkbox"]):not([type="radio"]):not([type="range"]):not([type="color"]):not([type="button"])')) });
      document.addEventListener('focusin', focus); document.addEventListener('focusout', focus); window.addEventListener('focus', focus);
      setTimeout(focus, 0);
    }
    if (book.mode === 'edit' && query.get('view') === 'editor') {
      renderEditor(root, book, template, query.get('spread') ?? '', query.has('editor') ? { editor: query.get('editor')! } : { element: query.get('element') ?? '' },
        query.has('readonly'), query.get('presentation') === 'inline' ? 'inline' : 'dialog', query.get('page') === 'left' ? 'left' : query.get('page') === 'right' ? 'right' : undefined);
      return;
    }
    if (book.mode === 'edit' && query.get('view') === 'layout-picker') {
      renderLayoutPicker(root, book, template, query.get('spread') ?? '', query.get('family') ?? '', query.has('readonly'),
        query.get('page') === 'right' ? 'right' : query.get('page') === 'left' ? 'left' : undefined);
      return;
    }
    // Standalone panel and canvas captures (`view=thumbs`, `view=layouts`, `view=canvas`) keep one React root,
    // template module and book index alive across consecutive batches of the same revision instead of reloading via `loadURL`.
    const panelView = book.mode === 'edit' && window.parent === window && parseSentinel(query.get('sentinel'))
      ? (query.get('view') === 'thumbs' ? 'thumbs' : query.get('view') === 'layouts' ? 'layouts' : query.get('view') === 'canvas' ? 'canvas' : undefined) : undefined;
    if (panelView) {
      const preparePanelBook = (next: RenderProject) => {
        completeCover(next);
        if (panelView !== 'canvas') {
          for (const photo of Object.values(next.photos)) photo.src = photo.src.replace(/\/photo\/([\w-]+)$/, '/thumb/$1');
        }
        next.view = frameView(panelView);
      };
      preparePanelBook(book);
      let currentRevision = location.pathname.split('/')[2] ?? '';
      let spreads = book.project.spreads;
      let sequence = pageSequence(spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format);
      let { chains, cover: coverTexts, positions } = textAssignments(book, template);
      let baseIndex = bookIndex(book, template, sequence);
      configureRenderedImages({
        mode: 'preview',
        pixelRatio: panelView === 'canvas' ? Math.min(window.devicePixelRatio || 1, 2) : 0.5,
        concurrency: panelView === 'canvas' ? 2 : 1,
        timeoutMs: pictureTimeoutMs.preview,
        previewCache: '/render/' + currentRevision + '/picture/',
        pictureScopes: book.template.pictureScopes,
        templateHash: book.template.hash,
        standIns: panelView === 'layouts',
      });
      let renderError: unknown;
      const react = createRoot(root, { onUncaughtError: (error) => { renderError = error; } });
      let batchRun = 0;
      let stopBatch = () => {};
      // The batch the page is running. The app returns a cancelled capture's window to its pool at once, while that
      // batch may still be waiting for fonts or pictures; a new batch waits for it, so two never share the root.
      let running: Promise<unknown> = Promise.resolve();
      const updatePanelBook = (next: RenderProject, revisionId: string) => {
        preparePanelBook(next);
        book = next;
        if (revisionId) currentRevision = revisionId;
        setTemplateFiles(book.files);
        spreads = book.project.spreads;
        sequence = pageSequence(spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format);
        ({ chains, cover: coverTexts, positions } = textAssignments(book, template));
        baseIndex = bookIndex(book, template, sequence);
        configureRenderedImages({
          mode: 'preview',
          pixelRatio: panelView === 'canvas' ? Math.min(window.devicePixelRatio || 1, 2) : 0.5,
          concurrency: panelView === 'canvas' ? 2 : 1,
          timeoutMs: pictureTimeoutMs.preview,
          previewCache: '/render/' + currentRevision + '/picture/',
          pictureScopes: book.template.pictureScopes,
          templateHash: book.template.hash,
          standIns: panelView === 'layouts',
        });
      };

      const runPanelBatch = async (batchQuery: URLSearchParams, navigate: boolean, myRun: number, stopped: Promise<void>) => {
        configureRenderedImages({ restoredOnly: batchQuery.get('pictures') === 'restored' });
        if (navigate) {
          resetRenderReady();
          window.imageflowLayoutGeometry = undefined;
          window.imageflowSheetMetadata = undefined;
          const globals = window as unknown as Record<string, unknown>;
          if (typeof globals.__mapDraws === 'number') globals.__mapDraws = 0;
          if (Array.isArray(globals.__mapDrawDetails)) globals.__mapDrawDetails = [];
          history.replaceState(null, '', '/render/' + currentRevision + '?' + batchQuery.toString());
        }
        for (const old of document.querySelectorAll('.if-capture-sentinel')) old.remove();
        renderError = undefined;
        flushSync(() => react.render(null));
        root.className = 'if-preview';
        root.removeAttribute('style');
        if (panelView === 'layouts') {
          const shared: SharedPanelRender = { react, sequence, index: baseIndex, query: batchQuery, getError: () => renderError,
            current: () => myRun === batchRun, stopped };
          const spreadId = batchQuery.get('spread') ?? '';
          if (spreadId === coverInstance) {
            await renderCoverLayouts(root, book, template, info!, sequence, shared);
          } else {
            await renderLayouts(root, book, template, info!, spreadId,
              batchQuery.get('page') === 'right' ? 'right' : batchQuery.get('page') === 'left' ? 'left' : undefined, shared);
          }
          return;
        }
        const maxIds = panelView === 'canvas' ? maxCanvasIds : maxThumbnailIds;
        const captureTiles = [...new Set(batchQuery.getAll('tile'))]
          .filter((id) => id === coverInstance || spreads.some(({ id: spread }) => spread === id)).slice(0, maxIds);
        if (!captureTiles.length) throw new Error('No sheets requested.');
        const capturedIds = new Set(captureTiles);
        configureRenderedImages({ activeSpreads: capturedIds });
        const activeChains = [...chains].filter(([, chain]) => chain.some(target => capturedIds.has(target.spread)));
        const needed = new Set(capturedIds);
        for (const [, chain] of activeChains) for (const target of chain) needed.add(target.spread);
        const visible = spreads.map((spread, i) => ({ spread, i })).filter(({ spread }) => needed.has(spread.id));
        const covered = capturedIds.has(coverInstance) ? coverOf(book, template, sequence) : undefined;
        const covers = covered && coverTemplate(template);
        const index = { ...baseIndex, lookups: new Map<string, AnchorLookup>() };
        const renderSpreads = (facing: FacingResolution) => [covered && covers && <div className="if-spread-container" data-span="spread" data-spread={coverInstance}
          data-layout={book.project.cover?.definition} key={coverInstance}>
          <CoverSheet book={book} template={covers} cover={book.project.cover} geometry={covered.cover.geometry} interiorPages={covered.interiorPages} index={index} positions={positions} placeholder />
        </div>, ...visible.map(({ spread, i }) => {
          const viewNode = <SpreadView book={book} spread={spread} template={template} format={format} positions={positions}
            page={sequence.spreads[i].page} index={index} renderPhotos={capturedIds.has(spread.id)} lazyPhotos={false} facing={facing} />;
          return <div className="if-spread-container" data-span={sequence.spreads[i].span} data-spread={spread.id} data-layout={spread.definition} key={spread.id}>
            {viewNode}
          </div>;
        })];
        const facingRequested = new Set<string>();
        pauseRenderedImages(true);
        try {
          flushSync(() => react.render(renderSpreads({ requested: facingRequested })));
          if (renderError) throw renderError;
          const facingPlan = format.facingPages ? planFacingPass(visible.map(({ spread }) => spread), facingRequested) : { toResolve: [], cycles: [] };
          if (facingPlan.toResolve.length) {
            await document.fonts.ready;
            if (myRun !== batchRun) return;
            const resolved = new Map<string, FacingPage>();
            for (const { spread, requester, facing } of facingPlan.toResolve) {
              const pageEl = root.querySelector<HTMLElement>(
                '.if-spread-container[data-spread="' + CSS.escape(spread.id) + '"] [' + pageAttribute + '="' + facing + '"] .if-page',
              );
              const measured = pageEl ? measureFacingPage(pageEl, spread, facing, book, template, format, positions) : undefined;
              if (measured) resolved.set(spread.id + ':' + requester, measured);
            }
            if (resolved.size) {
              flushSync(() => react.render(renderSpreads({ resolved })));
              if (renderError) throw renderError;
            }
          }
        } finally {
          pauseRenderedImages(false);
        }
        await settleRestoredImages();
        if (myRun !== batchRun) return;
        const images = decodable(root).filter((image) => !image.closest('.if-rendered-image'));
        await settle(images);
        if (myRun !== batchRun) return;
        // Standalone captures discard findings: validate structure, flow text into place and skip the checks and
        // measurements that only build the findings the book view already reports.
        // A warm frame reused across spreads may keep a container DOM node (matched by React key) that was
        // hidden as a text-chain neighbour on the previous spread; unhide all containers before layout/validation.
        for (const container of root.querySelectorAll<HTMLElement>('.if-spread-container')) {
          container.hidden = false;
        }
        const containers = [...root.querySelectorAll<HTMLElement>('.if-spread-container')].filter(({ dataset }) => dataset.spread !== coverInstance);
        const validated = new Map(visible.map(({ spread }, n) =>
          [spread.id, validateSpread(containers[n], spread, template, format, spread.id, [], [], undefined, undefined, false)] as const));
        const coverContainer = root.querySelector<HTMLElement>('.if-spread-container[data-spread="' + coverInstance + '"]');
        if (covers && coverContainer) flowCoverTexts(covers, book, coverTexts, coverTextBoxes(coverContainer), [], [], false);
        for (const [source, chain] of activeChains) {
          flowText(template, book, source, chain, (spread) => validated.get(spread)!.boxes, (spread, text) => ({ message: text, spread }), [], [], false);
        }
        // Spreads mounted only to flow text into stay in React's tree, hidden: the next batch unmounts them with
        // `react.render(null)`, which fails on a node already taken out of the page.
        for (const container of root.querySelectorAll<HTMLElement>('.if-spread-container')) {
          const id = container.dataset.spread;
          if (id && id !== coverInstance && !capturedIds.has(id)) container.hidden = true;
        }
        const laidOut: LaidSheet[] = [...validated].filter(([spread]) => capturedIds.has(spread))
          .map(([spread, { sheet }]) => ({ spread, sheet }));
        const coverDrawn = coverContainer?.querySelector<HTMLElement>('.if-cover-sheet');
        if (covered && coverDrawn) laidOut.unshift({ spread: coverInstance, sheet: coverDrawn, widthMm: covered.cover.geometry.sheet.width, heightMm: covered.cover.geometry.sheet.height });
        layoutBook(root, laidOut, panelView, format, undefined, true);
        await finishLayoutPreviews(root, batchQuery, stopped);
        if (myRun !== batchRun) return;
        publish({ state: 'ready', template: info!, pages: sequence.count, units: [], errors: [], warnings: [], flow: {}, anchors: baseIndex.anchors });
      };

      const startPanelBatch = (batchQuery: URLSearchParams, navigate: boolean, revisionData?: RenderProject, revisionId?: string) => {
        // Counted before waiting, so the batch still running stops at its next pause instead of finishing.
        const myRun = ++batchRun;
        stopBatch();
        const stopped = new Promise<void>((resolve) => { stopBatch = resolve; });
        const run = running.then(() => {
          if (myRun !== batchRun) return undefined;
          if (revisionData) updatePanelBook(revisionData, revisionId ?? '');
          return runPanelBatch(batchQuery, navigate, myRun, stopped);
        });
        running = run.catch(() => {});
        return { run, myRun };
      };
      window.imageflowStopPanelBatch = () => { batchRun++; stopBatch(); };
      window.imageflowRunPanelBatch = async (search: string, revisionData?: RenderProject, revisionId?: string) => {
        const { run, myRun } = startPanelBatch(new URLSearchParams(search), true, revisionData, revisionId);
        try {
          await run;
        } catch (error) {
          if (myRun === batchRun) {
            const message = error instanceof Error ? error.message : 'The template could not be rendered.';
            publish({ state: 'error', message, template: info });
          }
        }
        if (myRun !== batchRun) return { status: { state: 'error', message: 'Batch superseded.' }, preview: undefined };
        return { status: window.imageflowRenderStatus ?? { state: 'error', message: 'Batch superseded.' }, preview: window.imageflowPreview };
      };
      await startPanelBatch(query, false).run;
      return;
    }
    // Live single-spread iframe mounted directly inside a host CSS Grid sheet slot (`LiveSheetFrame`).
    // Renders only the requested sheet (plus its text-flow chain), scales to fill 100% of the iframe at any zoom,
    // and handles inline editing hiding, live custom crop previews, provisional photo deletion and progressive pictures.
    // Ordinary edits of the same book and template arrive as `sheet-revision` messages and reconcile the same React
    // root in place, keeping the loaded template module, warm memoize() caches, fonts and unchanged pictures.
    if (book.mode === 'edit' && query.get('view') === 'sheet') {
      let targetId = query.get('spread') ?? '';
      let isCover = targetId === coverInstance;
      if (!isCover && !book.project.spreads.some(({ id }) => id === targetId)) throw new Error('Spread does not exist.');
      // Not in the live editor, where it would take time from whoever works there.
      configureRenderedImages({ layoutCopies: window.parent === window });
      window.imageflowSheetPictures = { drawing: renderedImagesDrawing, settle: async () => (await settleRenderedImages()).length };
      // Allows hidden preview renderers (CEFPreviewRenderer.sheet) to switch spreads in-place without
      // reloading HTML, React, fonts, or the template bundle on every sheet of a book.
      (window as unknown as { imageflowRunSheetPreview?: (search: string) => Promise<boolean> }).imageflowRunSheetPreview = async (search: string) => {
        const next = new URLSearchParams(search).get('spread') ?? '';
        if (!next) return false;
        window.imageflowRenderStatus = undefined;
        await new Promise<void>((resolve) => {
          const request = ++latestUpdate;
          updateQueue = updateQueue.then(async () => {
            if (request !== latestUpdate) return resolve();
            try {
              await applySheet(currentBook, renderedRevision, true, next);
              fitSheet();
              await afterPaint();
            } catch (error) {
              const message = error instanceof Error ? error.message : 'The sheet could not be rendered.';
              window.imageflowRenderStatus = { state: 'error', message };
            }
            resolve();
          });
        });
        return true;
      };
      let currentBook = book;
      let renderedRevision = location.pathname.split('/')[2] ?? '';
      // Cached book-level layout metadata for the current (book, revision) so in-place spread switches
      // do not recompute pageSequence, textAssignments, bookIndex, and pageTitles across every spread.
      let cachedBookMeta: {
        book: RenderProject;
        revision: string;
        sequence: ReturnType<typeof pageSequence>;
        chains: ReturnType<typeof textAssignments>['chains'];
        coverTexts: ReturnType<typeof textAssignments>['cover'];
        positions: ReturnType<typeof textAssignments>['positions'];
        baseIndex: ReturnType<typeof bookIndex>;
        unnamed: Map<string, unknown>;
        sheetTitles: Record<string, string>;
      } | undefined;
      let targetSheet: HTMLElement | undefined;
      let currentLaid: LaidSheet | undefined;
      let hidden: HTMLElement[] = [];
      let latestInline: Record<string, unknown> | undefined;
      let latestProvisional: Record<string, unknown> | undefined;
      let elements: ResizeObserver | undefined;
      let mutations: MutationObserver | undefined;
      let measuring = false;
      let renderError: unknown;
      const react = createRoot(root, { onUncaughtError: (error) => { renderError = error; } });
      root.classList.add('if-preview');

      const paintInlineEditing = () => {
        for (const node of hidden) node.removeAttribute('data-if-editing');
        hidden = [];
        if (!targetSheet || !latestInline || latestInline.spread !== targetId) return;
        const { element, page, edits, occurrence } = latestInline;
        if (typeof element === 'string') {
          hidden = findDeclared(targetSheet, { element, page: page === 'left' || page === 'right' ? page : undefined }).map(({ node }) => node);
        } else if (typeof edits === 'string') {
          const marked = [...targetSheet.querySelectorAll<HTMLElement>(markedNodes)]
            .filter((node) => pageOf(node) === (page === 'left' || page === 'right' ? page : undefined))
            .filter((node) => markedEdits(node).join(' ') === edits)[Number(occurrence) || 0];
          if (marked) hidden = [marked];
        }
        for (const node of hidden) node.setAttribute('data-if-editing', '');
      };
      const paintProvisionalEmpty = () => {
        for (const node of root.querySelectorAll<HTMLElement>('[data-provisional-empty]')) node.removeAttribute('data-provisional-empty');
        const data = latestProvisional;
        if (!targetSheet || !data || data.spread !== targetId || typeof data.box !== 'string') return;
        for (const node of targetSheet.querySelectorAll<HTMLElement>('[data-box]')) {
          if (node.getAttribute('data-box') === data.box && (data.page === undefined || pageOf(node) === data.page)) node.setAttribute('data-provisional-empty', '');
        }
      };
      const applyFitScale = () => {
        if (!targetSheet) return;
        const width = root.clientWidth;
        if (!width || !targetSheet.offsetWidth) return;
        const scale = Math.max(0.01, width / targetSheet.offsetWidth);
        targetSheet.style.setProperty('--if-zoom', String(scale));
        targetSheet.parentElement!.dataset.fitted = '';
      };
      const fitSheet = () => {
        if (!targetSheet || !currentLaid) return;
        applyFitScale();
        if (!root.clientWidth || !targetSheet.offsetWidth) return;
        const metadata = measureSheetMetadata(currentLaid, format);
        // For the native app, which keeps it beside the picture of the sheet.
        window.imageflowSheetMetadata = [metadata];
        post({ type: 'sheet-geometry', spread: targetId, revision: renderedRevision, metadata });
      };
      const remeasure = () => {
        if (measuring) return;
        measuring = true;
        requestAnimationFrame(() => { measuring = false; fitSheet(); });
      };

      const applySheet = async (nextBook: RenderProject, revisionId: string, isUpdate: boolean, nextSpread?: string) => {
        if (nextSpread !== undefined && nextSpread !== targetId) {
          targetId = nextSpread;
          isCover = targetId === coverInstance;
          if (!isCover && !nextBook.project.spreads.some(({ id }) => id === targetId)) throw new Error('Spread does not exist.');
          try {
            history.replaceState(null, '', location.pathname + '?view=sheet&spread=' + encodeURIComponent(targetId));
          } catch {}
        }
        const sameBook = isUpdate && cachedBookMeta && cachedBookMeta.book === nextBook && cachedBookMeta.revision === revisionId;
        if (!sameBook) completeCover(nextBook);
        currentBook = nextBook;
        nextBook.view = frameView('sheet');
        setTemplateFiles(nextBook.files);
        configureRenderedImages({
          mode: 'preview',
          pixelRatio: Math.min(window.devicePixelRatio || 1, 2),
          concurrency: 2,
          timeoutMs: pictureTimeoutMs.preview,
          activeSpreads: new Set([targetId]),
          previewCache: '/render/' + revisionId + '/picture/',
          pictureScopes: nextBook.template.pictureScopes,
          templateHash: nextBook.template.hash,
          standIns: false,
        });
        const { spreads } = nextBook.project;
        const lookups = new Map<string, AnchorLookup>();
        let sequence: ReturnType<typeof pageSequence>;
        let chains: ReturnType<typeof textAssignments>['chains'];
        let coverTexts: ReturnType<typeof textAssignments>['cover'];
        let positions: ReturnType<typeof textAssignments>['positions'];
        let baseIndex: ReturnType<typeof bookIndex>;
        let unnamed: Map<string, unknown>;
        let sheetTitles: Record<string, string>;
        if (sameBook && cachedBookMeta) {
          ({ sequence, chains, coverTexts, positions, baseIndex, unnamed, sheetTitles } = cachedBookMeta);
        } else {
          sequence = pageSequence(spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format);
          const assigned = textAssignments(nextBook, template);
          chains = assigned.chains;
          coverTexts = assigned.cover;
          positions = assigned.positions;
          baseIndex = bookIndex(nextBook, template, sequence);
          unnamed = new Map<string, unknown>();
          sheetTitles = pageTitles(nextBook, template, sequence, { ...baseIndex, lookups }, positions, (spread, error) => unnamed.set(spread, error));
          cachedBookMeta = { book: nextBook, revision: revisionId, sequence, chains, coverTexts, positions, baseIndex, unnamed, sheetTitles };
          // The native app lists all sheets by these names, so they do not wait for this one's fonts and pictures. One that
          // its layout fails to name is not among them; it still fails this sheet, below.
          post({ type: 'sheet-names', revision: revisionId, names: Object.fromEntries(spreads.filter(({ id }) => !unnamed.has(id))
            .map((spread) => [spread.id, sheetTitles[spread.id] ?? sheetLayoutLabel(template.spreads, spread) ?? spread.definition])) });
        }
        const index = { ...baseIndex, lookups };
        const activeChains = [...chains].filter(([, chain]) => chain.some((target) => target.spread === targetId));
        const needed = new Set<string>(isCover ? [] : [targetId]);
        for (const [, chain] of activeChains) for (const target of chain) needed.add(target.spread);
        const visible = spreads.map((spread, i) => ({ spread, i })).filter(({ spread }) => needed.has(spread.id));
        const covered = isCover ? coverOf(nextBook, template, sequence) : undefined;
        const covers = covered && coverTemplate(template);
        const renderNodes = (facing: FacingResolution) => [covered && covers && <div className="if-spread-container" data-span="spread" data-spread={coverInstance}
          data-layout={nextBook.project.cover?.definition} key={coverInstance}>
          <CoverSheet book={nextBook} template={covers} cover={nextBook.project.cover} geometry={covered.cover.geometry} interiorPages={covered.interiorPages} index={index} positions={positions} placeholder />
        </div>, ...visible.map(({ spread, i }) => (
          <div className="if-spread-container" data-span={sequence.spreads[i].span} data-spread={spread.id} data-layout={spread.definition} key={spread.id}>
            <SpreadView book={nextBook} spread={spread} template={template} format={format} positions={positions}
              page={sequence.spreads[i].page} index={index} renderPhotos={spread.id === targetId} lazyPhotos={false} facing={facing} />
          </div>
        ))];
        const facingRequested = new Set<string>();
        let sheetFacingCycles: { spread: string; page: PageSide }[] = [];
        renderError = undefined;
        pauseRenderedImages(true);
        try {
          flushSync(() => react.render(renderNodes({ requested: facingRequested })));
          if (renderError) throw renderError;
          const facingPlan = format.facingPages ? planFacingPass(visible.map(({ spread }) => spread), facingRequested) : { toResolve: [], cycles: [] };
          sheetFacingCycles = facingPlan.cycles;
          if (facingPlan.toResolve.length) {
            await document.fonts.ready;
            const resolved = new Map<string, FacingPage>();
            for (const { spread, requester, facing } of facingPlan.toResolve) {
              const pageEl = root.querySelector<HTMLElement>(
                '.if-spread-container[data-spread="' + CSS.escape(spread.id) + '"] [' + pageAttribute + '="' + facing + '"] .if-page',
              );
              const measured = pageEl ? measureFacingPage(pageEl, spread, facing, nextBook, template, format, positions) : undefined;
              if (measured) resolved.set(spread.id + ':' + requester, measured);
            }
            if (resolved.size) {
              flushSync(() => react.render(renderNodes({ resolved })));
              if (renderError) throw renderError;
            }
          }
        } finally {
          pauseRenderedImages(false);
        }
        await settleRestoredImages();
        await settle(decodable(root).filter((image) => !image.closest('.if-rendered-image')));
        await document.fonts.ready;
        // Measurements and text flow read unscaled CSS pixels. A warm frame still carries the previous revision's
        // transform scale (`--if-zoom`), so reset it while laying out the new revision; fonts are ready already, and
        // the fitted scale is restored before anything else awaits so no frame paints at unscaled size.
        const layingOut = isCover ? root.querySelector<HTMLElement>('.if-cover-sheet')
          : root.querySelector<HTMLElement>('.if-spread-container[data-spread="' + CSS.escape(targetId) + '"] > .if-sheet');
        layingOut?.style.setProperty('--if-zoom', '1');
        const photos = { pending: (id: string) => !!nextBook.sources?.['photo:' + id]?.pending, resolution: newResolution(template.format.output.resolution?.min) };
        const sheetErrors: Issue[] = [], sheetWarnings: Issue[] = [];
        for (const error of unnamed.values()) throw error;
        const whereSheet = spreads.map((spread, i) => pagesText(sequence.spreads[i].page) + ' · ' + (sheetTitles[spread.id] ?? sheetLayoutLabel(template.spreads, spread) ?? spread.definition));
        const locatedSheet = (spread: string, text: string): Issue => spread === coverInstance
          ? { message: text, ...coverLocation }
          : { message: text, spread, where: whereSheet[spreads.findIndex(({ id }) => id === spread)] };
        const targetSpread = !isCover ? spreads.find(({ id }) => id === targetId) : undefined;
        if (targetSpread) {
          for (const { page, state: stateItem } of shownLayoutStates(targetSpread)) {
            const definition = template.spreads[stateItem.definition];
            if (!definition) continue;
            const found = layoutStateFindings(nextBook, definition, stateItem, { ...locatedSheet(stateItem.id, ''), ...onPage(page) }, 'on ' + stateItem.id);
            sheetErrors.push(...found.errors);
            sheetWarnings.push(...found.warnings);
          }
        }
        // A warm frame reused across spreads may keep a container DOM node (matched by React key) that was
        // hidden as a text-chain neighbour on the previous spread; unhide all containers before layout/validation.
        for (const container of root.querySelectorAll<HTMLElement>('.if-spread-container')) {
          container.hidden = false;
        }
        const containers = [...root.querySelectorAll<HTMLElement>('.if-spread-container')].filter(({ dataset }) => dataset.spread !== coverInstance);
        const validated = new Map(visible.map(({ spread, i }, n) =>
          [spread.id, validateSpread(containers[n], spread, template, format, whereSheet[i],
            spread.id === targetId ? sheetWarnings : [], spread.id === targetId ? sheetErrors : [], photos)] as const));
        const coverContainer = root.querySelector<HTMLElement>('.if-spread-container[data-spread="' + coverInstance + '"]');
        if (isCover && covered && covers && coverContainer && nextBook.project.cover && !nextBook.coverUnsaved) {
          for (const found of [coverPlanFindings(nextBook, covers, covered, sequence, false), coverSheetFindings(nextBook, covers, covered, coverContainer, photos, coverTexts)]) {
            sheetErrors.push(...found.errors);
            sheetWarnings.push(...found.warnings);
          }
        } else if (covers && coverContainer) {
          flowCoverTexts(covers, nextBook, coverTexts, coverTextBoxes(coverContainer), sheetErrors, sheetWarnings);
        }
        for (const [source, chain] of activeChains) {
          flowText(template, nextBook, source, chain, (spread) => validated.get(spread)!.boxes, locatedSheet, sheetErrors, sheetWarnings);
        }
        for (const { spread, page } of sheetFacingCycles) {
          if (spread === targetId) sheetWarnings.push({
            ...locatedSheet(spread, 'Both pages read their facing page’s layout, so neither can align to the other.'),
            code: 'facing-cycle', ...onPage(page),
            suggestion: 'Have only one page of this spread align to the facing page, or switch one side to a fixed layout.',
          });
        }
        for (const { spread, page, anchor, found } of lookups.values()) {
          if (spread !== targetId) continue;
          sheetWarnings.push(found ? {
            ...locatedSheet(spread, found + ' spreads declare anchor ' + anchor + '; this spread uses the first.'), code: 'anchor-ambiguous', ...onPage(page),
            details: { anchor, declared: found },
            suggestion: 'Give each anchor a unique ID in the layouts\' anchors(), or list them with ctx.book.anchors(' + JSON.stringify(anchor) + ').',
          } : {
            ...locatedSheet(spread, 'No spread declares anchor ' + anchor + '.'), code: 'anchor-missing', ...onPage(page), details: { anchor },
            suggestion: 'Insert a spread whose layout declares anchor ' + anchor + ', or change the referenced anchor ID.',
          });
        }
        const sheetUnits: { side: PrintSide; spread: string; where: string }[] = sequence.spreads.flatMap(({ sides }, i) =>
          sides.map((side) => ({ side, spread: spreads[i].id, where: whereSheet[i] })));
        const sheetStatus: RenderStatus = {
          state: 'ready', template: info!, pages: sequence.count, units: sheetUnits,
          errors: sheetErrors, warnings: withoutReported(sheetWarnings, sheetErrors),
          flow: Object.fromEntries(Object.entries(positions).map(([key, { meta: _meta, partCount, ...position }]) => [key, { ...position, parts: partCount }])),
          anchors: index.anchors, titles: sheetTitles, photoResolution: photos.resolution,
        };
        window.imageflowRenderStatus = sheetStatus;
        for (const container of root.querySelectorAll<HTMLElement>('.if-spread-container')) {
          container.hidden = container.dataset.spread !== targetId;
        }
        const nextSheet = isCover ? coverContainer?.querySelector<HTMLElement>('.if-cover-sheet') : validated.get(targetId)?.sheet;
        if (!nextSheet) throw new Error('Sheet did not render.');
        const laid: LaidSheet = isCover && covered
          ? { spread: coverInstance, sheet: nextSheet, widthMm: covered.cover.geometry.sheet.width, heightMm: covered.cover.geometry.sheet.height }
          : { spread: targetId, sheet: nextSheet, widthMm: format.spreadWidth, heightMm: format.height };
        root.classList.add('if-book', 'if-view-sheet');
        elements?.disconnect();
        mutations?.disconnect();
        for (const node of hidden) node.removeAttribute('data-if-editing');
        hidden = [];
        targetSheet = nextSheet;
        currentLaid = laid;
        renderedRevision = revisionId;
        applyFitScale();
        if (isUpdate) latestProvisional = undefined;
        paintInlineEditing();
        paintProvisionalEmpty();
        elements = new ResizeObserver(remeasure);
        mutations = new MutationObserver((records) => {
          // Ignore style/attribute updates strictly inside photo boxes (such as 60 fps crop-preview gestures) so dragging
          // a crop does not remeasure and repost sheet geometry every frame.
          if (records.every((record) => {
            const el = record.target instanceof Element ? record.target : record.target.parentElement;
            const photoBox = el?.closest('[data-box-type="photo"]');
            return !!photoBox && el !== photoBox;
          })) return;
          remeasure();
        });
        for (const { node, kind } of declaredNodes(targetSheet)) if (kind === 'element') elements.observe(node);
        const spreadEl = targetSheet.querySelector('.if-spread') ?? targetSheet;
        mutations.observe(spreadEl, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['class', 'style', 'hidden', 'open'] });
        return sheetStatus;
      };

      let latestUpdate = 0;
      let updateQueue: Promise<void> = Promise.resolve();
      const scheduleUpdate = (revisionId: string, data: RenderProject, nextSpread?: string) => {
        const request = ++latestUpdate;
        updateQueue = updateQueue.then(async () => {
          if (request !== latestUpdate) return;
          const spreadId = nextSpread ?? targetId;
          try {
            await applySheet(data, revisionId, true, spreadId);
            if (request !== latestUpdate) return;
            fitSheet();
            await afterPaint();
            if (request !== latestUpdate) return;
            post({ type: 'sheet-ready', spread: spreadId, revision: revisionId });
            publish(window.imageflowRenderStatus!);
          } catch (error) {
            if (request !== latestUpdate) return;
            const message = error instanceof Error ? error.message : 'The sheet could not be rendered.';
            post({ type: 'sheet-update-failed', spread: spreadId, revision: revisionId, message });
          }
        });
      };
      window.addEventListener('message', (event: MessageEvent) => {
        if (event.source !== parent || event.origin !== editorURL.slice(0, -1)) return;
        const data = event.data;
        if (data?.type === 'inline-editing') {
          latestInline = data;
          paintInlineEditing();
          const key = data.key;
          void afterPaint().then(() => post({ type: 'inline-editing-applied', key }));
        } else if (data?.type === 'crop-preview') {
          const { spread, box, page, placement } = data;
          const valid = placement && [placement.centerX, placement.centerY, placement.zoom].every(Number.isFinite);
          if (spread === targetId && typeof box === 'string' && valid) {
            setLivePlacement(spread, box, { centerX: Math.min(1, Math.max(0, placement.centerX)), centerY: Math.min(1, Math.max(0, placement.centerY)),
              zoom: Math.min(20, Math.max(1, placement.zoom)) }, page === 'left' || page === 'right' ? page : undefined);
          } else setLivePlacement('', '', undefined);
        } else if (data?.type === 'provisional-empty') {
          latestProvisional = typeof data.box === 'string' ? data : undefined;
          paintProvisionalEmpty();
        } else if (data?.type === 'sheet-pictures') {
          // The native app keeps a picture of the sheet that leaves the editor, and asks whether its pictures are in it.
          const { drawing, settle } = window.imageflowSheetPictures!;
          const answer = (state: 'drawn' | 'drawing' | 'failed') => event.ports[0]?.postMessage(state);
          if (drawing()) answer('drawing');
          else void Promise.all([settle(), afterPaint()]).then(([failed]) => answer(drawing() ? 'drawing' : failed ? 'failed' : 'drawn'));
        } else if (data?.type === 'sheet-revision') {
          if (typeof data.spread !== 'string' || typeof data.revision !== 'string' || !data.data || typeof data.data !== 'object') return;
          // Its sheet too: the switch to it may still wait in the queue, and this replaces it.
          scheduleUpdate(data.revision, data.data as RenderProject, data.spread);
        } else if (data?.type === 'sheet-spread') {
          if (typeof data.spread !== 'string' || !data.spread) return;
          // The editor waits for an answer, and loads the sheet in a new frame after this one.
          if (data.revision !== renderedRevision) return post({ type: 'sheet-update-failed', spread: data.spread, revision: data.revision, message: 'The frame has another revision.' });
          scheduleUpdate(renderedRevision, currentBook, data.spread);
        } else if (data?.type === 'locate-owner') {
          // The host's On-this-spread list selects a box or element (the native Inspector): the frame only
          // names where it is drawn, in its own viewport's CSS pixels, and the app's own click handling opens
          // the editor. A point inside the node wins that nothing the app would open instead covers it — a
          // node declared later (drawn on top, App.tsx locate's findLast), or a marked node that is not the
          // box's own (an inline text over a photo opens the text editor first, exactly as a real click there
          // would); own nodes (their edits or owner name this box) let the click through to it.
          const request = Number(data.request);
          const page = data.page === 'left' || data.page === 'right' ? data.page : undefined;
          if (typeof data.edits === 'string' && data.edits) {
            // An inline text (or another standalone marked node): find the marked node by its page, fields and
            // occurrence, and name the centre of its rectangle as the point the app's click handling opens.
            const occurrence = Number(data.occurrence) || 0;
            const marked = targetSheet ? [...targetSheet.querySelectorAll<HTMLElement>(markedNodes)]
              .filter((node) => pageOf(node) === page)
              .filter((node) => markedEdits(node).join(' ') === data.edits)[occurrence] : undefined;
            if (!marked || !marked.isConnected) { post({ type: 'owner-rect', request, found: false }); return; }
            const rect = marked.getBoundingClientRect();
            const inside = (x: number, y: number) => {
              const hit = document.elementFromPoint(x, y);
              return !!hit && (hit === marked || marked.contains(hit));
            };
            let point: [number, number] = [rect.left + rect.width / 2, rect.top + rect.height / 2];
            if (!inside(point[0], point[1])) {
              search: for (let gy = 1; gy <= 6; gy++) for (let gx = 1; gx <= 6; gx++) {
                const x = rect.left + rect.width * gx / 7, y = rect.top + rect.height * gy / 7;
                if (inside(x, y)) { point = [x, y]; break search; }
              }
            }
            post({ type: 'owner-rect', request, found: true, x: point[0] - rect.left, y: point[1] - rect.top,
              width: rect.width, height: rect.height, point });
            return;
          }
          const target = typeof data.box === 'string' ? { box: data.box as string, page }
            : typeof data.element === 'string' ? { element: data.element as string, page } : undefined;
          const found = targetSheet && target ? findDeclared(targetSheet, target)[0] : undefined;
          if (!found || !found.node.isConnected) { post({ type: 'owner-rect', request, found: false }); return; }
          const rect = found.node.getBoundingClientRect();
          const prefix = (found.kind === 'element' ? 'elements.' : 'boxes.') + found.id + '.';
          const declared = declaredNodes(targetSheet!);
          const later = declared.slice(declared.findIndex(({ node }) => node === found.node) + 1).map(({ node }) => node);
          const foreign = [...targetSheet!.querySelectorAll<HTMLElement>(markedNodes)].filter((node) => {
            if (node === found.node) return false;
            const edits = markedEdits(node);
            if (edits.length && edits.every((path) => path.startsWith(prefix))) return false;
            if (!node.dataset.inlineText && node.closest('[data-box], [data-box-rect], [data-element]') === found.node) return false;
            return true;
          });
          const covers = (x: number, y: number, node: Element) => {
            const r = node.getBoundingClientRect();
            return x >= r.left && x <= r.right && y >= r.top && y <= r.bottom;
          };
          const free = (x: number, y: number) => !later.some((node) => covers(x, y, node)) && !foreign.some((node) => covers(x, y, node));
          const pick = () => {
            const centre = [rect.left + rect.width / 2, rect.top + rect.height / 2];
            if (free(centre[0], centre[1])) return centre;
            for (let gy = 1; gy <= 4; gy++) for (let gx = 1; gx <= 4; gx++) {
              const x = rect.left + rect.width * gx / 5, y = rect.top + rect.height * gy / 5;
              if (free(x, y)) return [x, y];
            }
            return centre;
          };
          const [x, y] = pick();
          post({ type: 'owner-rect', request, found: true, x: x - rect.left, y: y - rect.top, width: rect.width, height: rect.height,
            point: [x, y] });
        }
      });

      const initialRevision = renderedRevision;
      await applySheet(book, initialRevision, false);
      fitSheet();
      new ResizeObserver(() => fitSheet()).observe(root);
      window.addEventListener('resize', fitSheet);
      await afterPaint();
      post({ type: 'sheet-ready', spread: targetId, revision: initialRevision });
      publish(window.imageflowRenderStatus!);
      return;
    }
    // A book's exterior cover renders on its own.
    if (['cover', 'cover-check', 'cover-artwork', 'cover-proof'].includes(query.get('view') ?? '') ||
        (book.mode === 'edit' && ['inline-text', 'layouts'].includes(query.get('view') ?? '') && query.get('spread') === coverInstance)) {
      const sequence = pageSequence(book.project.spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format);
      if (query.get('view') === 'layouts') await renderCoverLayouts(root, book, template, info, sequence);
      else await renderPhysicalCover(root, book, template, info, sequence, query, () => (guards?.calls ?? []).map(({ api }) => impureMessage(api)));
      return;
    }
    let mainRenderId = location.pathname.split('/')[2] ?? '';
    let stopStatusPictures: (() => void) | undefined;
    let mainRenderError: unknown;
    const mainReact = createRoot(root, { onUncaughtError: (error) => { mainRenderError = error; } });
    async function runMainRender(nextBook: RenderProject, revisionId?: string): Promise<void> {
      book = nextBook;
      if (revisionId) mainRenderId = revisionId;
      if (stopStatusPictures) { stopStatusPictures(); stopStatusPictures = undefined; }
      root.hidden = false;
      mainRenderError = undefined;
      if (book.mode === 'edit') setTemplateFiles(book.files);
    const present = query.get('view') === 'present';
    const proof: ProofOptions | undefined = book.mode === 'export' && query.get('view') === 'proof'
      ? { perPage: Math.max(1, Math.min(24, Number(query.get('per')) || 1)), title: query.get('title') ?? '', date: query.get('date') ?? '' } : undefined;
    const proofScale = proof && proofLayoutFor(format, proof.perPage).layout.scale;
    const edit = book.mode === 'edit' && !present;
    const check = !edit && query.get('view') === 'check';
    const artwork = !edit && query.get('view') === 'artwork' ? parsePreviewRequest(JSON.parse(query.get('request') ?? 'null')) : undefined;
    const inspect = !edit && query.has('inspect') ? inspectionSchema.parse(JSON.parse(query.get('inspect')!)) : undefined;
    const view: Exclude<BookView, 'sheet'> = present ? 'present' : query.get('view') === 'thumbs' ? 'thumbs' : query.get('view') === 'layouts' ? 'layouts' : 'book';
    const bookStatusMode = edit && query.get('view') === 'book-status' && window.parent === window;
    // A top-level thumbnail frame with a sentinel paints one batch of sheets for the app to capture (captureThumbnailArtwork).
    // It is not one of the editor's live iframes: neither the parent nor a viewport tells it which spreads are near.
    const captureTiles = edit && view === 'thumbs' && window.parent === window && parseSentinel(query.get('sentinel'))
      ? [...new Set(query.getAll('tile'))]
        .filter((id) => id === coverInstance || book.project.spreads.some(({ id: spread }) => spread === id)).slice(0, maxThumbnailIds)
      : [];
    const captured = captureTiles.length > 0;
    const capturedIds = new Set(captureTiles);
    // The thumbnails load photos as they come near the viewport. A capture paints its named sheets alone, so every photo
    // it needs is part of the render and the lazy loader never runs.
    const lazy = edit && (view === 'book' || view === 'thumbs') && !captured;
    const textEditor = edit && query.get('view') === 'inline-text';
    // Pictures drawn by <RenderedImage>: at the screen's resolution in the editor (smaller for thumbnails), cheaply
    // in the Book check, and at the format's target resolution for export (ADR 0006).
    const target = template.format.output.resolution?.target ?? 300;
    const startOf = (book: RenderProject) => book.project.spreads.find(({ id }) => id === query.get('spread'))?.id ?? book.project.spreads[0]?.id ?? '';
    // What each revision of the book needs before it renders: photo URLs for this view, and the picture settings.
    const prepare = (book: RenderProject) => {
      completeCover(book);
      if (present) book.mode = 'export';
      if (edit && view !== 'book') {
        for (const photo of Object.values(book.photos)) photo.src = photo.src.replace(/\/photo\/([\w-]+)$/, '/thumb/$1');
      }
      if (present) for (const photo of Object.values(book.photos)) photo.src = photo.src.replace('/photo/', '/proof-photo/');
      // The proof's photos are never print sized: a photo box asks for the size it shows on the sheet (exportSource,
      // loadProofPhotos), and template code that uses a photo's src as it is gets one as wide as a whole spread there.
      if (proofScale) {
        book.proofScale = proofScale;
        const widest = format.trim.width * (format.facingPages ? 2 : 1);
        for (const photo of Object.values(book.photos)) {
          photo.src = presentationPhotoSource(photo.src.replace('/photo/', '/proof-photo/'), proofPhotoPixels(widest, proofScale), false);
        }
      }
      if (edit) book.view = frameView(view);
      const standalone = book.pictureCache === false;
      // The proof draws pictures at the editor's pixel ratios, so the pictures it drew already serve (proof-sheet).
      configureRenderedImages(proofScale ? { mode: 'preview', pixelRatio: proofPixelRatio(proofScale), concurrency: 3,
        timeoutMs: pictureTimeoutMs.preview, previewCache: '/render/' + mainRenderId + '/picture/', wallClock: true } : present ? { mode: 'preview',
        pixelRatio: standalone
          ? presentationPicturePixelRatio({ width: innerWidth, height: innerHeight }, { width: format.spreadWidth, height: format.height }, window.devicePixelRatio || 1)
          : Math.min(window.devicePixelRatio || 1, 2),
        concurrency: standalone ? 1 : 3, timeoutMs: pictureTimeoutMs.preview,
        activeSpreads: new Set([startOf(book)]),
        // The editor's cached pictures: a map drawn in the book view shows in the presentation at once (vector
        // pictures are shared across pixel ratios). Omitted in the web viewer, which has no /picture/ cache.
        previewCache: standalone ? undefined : '/render/' + mainRenderId + '/picture/' } : edit ? { mode: 'preview', pixelRatio: view === 'book' ? Math.min(window.devicePixelRatio || 1, 2) : 0.5,
        concurrency: view === 'book' ? 2 : 1, timeoutMs: pictureTimeoutMs.preview,
        // A replacement of the book view or the thumbnails draws the pictures of the spreads on screen first, which the
        // editor names, and the others once it is ready (activateAllRenderedImages). Restoring every map of a long book
        // from the cache, which parses each one's SVG again, held each edit back by a second. A capture names its sheets.
        activeSpreads: captured ? new Set(captureTiles) : (view === 'book' || view === 'thumbs') && onScreen?.spreads ? new Set(onScreen.spreads) : undefined,
        previewCache: '/render/' + mainRenderId + '/picture/' }
        : printPictures(check ? 'check' : artwork || inspect ? 'preview' : 'export', target));
      // The picture cache's scope for each template file, and the Inspector's layout previews, which show a stand-in
      // for a picture they would have to draw.
      configureRenderedImages({ pictureScopes: book.template.pictureScopes, templateHash: book.template.hash, standIns: edit && view === 'layouts' });
    };
    prepare(book);
    if (edit && view === 'layouts') {
      await renderLayouts(root, book, template, info!, query.get('spread') ?? '',
        query.get('page') === 'right' ? 'right' : query.get('page') === 'left' ? 'left' : undefined);
      return;
    }
    const { spreads } = book.project;
    const sequence = pageSequence(spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format);
    const { chains, cover: coverTexts, positions } = textAssignments(book, template);
    const presentationStart = startOf(book);
    // Pagination, anchors and credits still use the whole book. Only mount the requested sheets and
    // the other boxes in their text chains, so a continuation starts at the same word as the canvas.
    const activeChains = [...chains].filter(([, chain]) => !captured || chain.some(target => capturedIds.has(target.spread)));
    const needed = new Set(capturedIds);
    if (captured) for (const [, chain] of activeChains) for (const target of chain) needed.add(target.spread);
    const visible = spreads.map((spread, i) => ({ spread, i })).filter(({ spread }) =>
      captured ? needed.has(spread.id) : !textEditor || spread.id === query.get('spread'));
    if (edit) root.classList.add('if-preview');
    const lookups = new Map<string, AnchorLookup>();
    // Every render the Book check and check_book report from times the layouts, a preview's included; an export does not.
    const layoutTimes = check || artwork || inspect || (edit && view === 'book') ? measureLayouts() : undefined;
    if (!layoutTimes) stopMeasuringLayouts();
    const index = { ...bookIndex(book, template, sequence), lookups };
    // The names the layouts give their pages, such as a calendar page's month, else the layouts' labels.
    const titles = pageTitles(book, template, sequence, index, positions);
    const where = spreads.map((spread, i) => {
      return pagesText(sequence.spreads[i].page) + ' · ' + (titles[spread.id] ?? sheetLayoutLabel(template.spreads, spread) ?? spread.definition);
    });
    // The editor's book view and its thumbnails show the exterior cover as the book's first sheet, drawn and checked as
    // its own render does (renderPhysicalCover), so the canvas edits it with the spreads.
    // A cover hidden from the canvas (View > Show Cover) is still drawn in the book view, out of sight and out of the
    // layout, so the live Book check keeps its findings; the thumbnails leave it out.
    const coverHidden = query.get('cover') === 'hidden';
    // A capture draws the cover only when its batch names it; the app hides it with `cover=hidden` otherwise.
    const covered = edit && !textEditor && (view === 'book' || (view === 'thumbs' && (captured || !coverHidden))) &&
      (!captured || capturedIds.has(coverInstance)) ? coverOf(book, template, sequence) : undefined;
    const covers = covered && coverTemplate(template);
    step('index');

    const layoutFailures = new Map<string, Failure>();
    const renderSpreads = (facing: FacingResolution) => [covered && covers && <div className={'if-spread-container' + (coverHidden && !captured ? ' if-cover-hidden' : '')} data-span="spread" data-spread={coverInstance}
      data-layout={book.project.cover?.definition} key={coverInstance}>
      <CoverSheet book={book} template={covers} cover={book.project.cover} geometry={covered.cover.geometry} interiorPages={covered.interiorPages} index={index} positions={positions} placeholder />
    </div>, ...visible.map(({ spread, i }) => {
      // A capture paints its named sheets alone; the others are there only so the book's texts flow as they do on the
      // page, and draw neither photos nor pictures.
      const view = <SpreadView book={book} spread={spread} template={template} format={format} positions={positions}
        page={sequence.spreads[i].page} index={index} renderPhotos={!captured || capturedIds.has(spread.id)}
        lazyPhotos={lazy || present || !!proof} facing={facing} />;
      return <div className="if-spread-container" data-span={sequence.spreads[i].span} data-spread={spread.id} data-layout={spread.definition} key={spread.id}>
        {edit ? view : <LayoutBoundary spread={spread.id} failures={layoutFailures}>{view}</LayoutBoundary>}
      </div>;
    })];
    const facingRequested = new Set<string>();
    let facingCycles: { spread: string; page: PageSide }[] = [];
    pauseRenderedImages(true);
    try {
      flushSync(() => mainReact.render(renderSpreads({ requested: facingRequested })));
      if (mainRenderError) throw mainRenderError;
      if (layoutFailures.size) throw new LayoutRenderError(layoutFailures);
      const facingPlan = format.facingPages
        ? planFacingPass(visible.map(({ spread }) => spread), facingRequested)
        : { toResolve: [], cycles: [] };
      facingCycles = facingPlan.cycles;
      if (facingPlan.toResolve.length) {
        await document.fonts.ready;
        const resolved = new Map<string, FacingPage>();
        for (const { spread, requester, facing } of facingPlan.toResolve) {
          const pageEl = root.querySelector<HTMLElement>(
            '.if-spread-container[data-spread="' + CSS.escape(spread.id) + '"] [' + pageAttribute + '="' + facing + '"] .if-page',
          );
          const measured = pageEl ? measureFacingPage(pageEl, spread, facing, book, template, format, positions) : undefined;
          if (!measured) continue;
          resolved.set(spread.id + ':' + requester, measured);
          // Clear pass-1 anchor lookups for the page being re-rendered so pass 2 records the final ones.
          const prefix = spread.id + '\u0000' + requester + '\u0000';
          for (const key of [...lookups.keys()]) if (key.startsWith(prefix)) lookups.delete(key);
        }
        if (resolved.size) {
          flushSync(() => mainReact.render(renderSpreads({ resolved })));
          if (mainRenderError) throw mainRenderError;
          if (layoutFailures.size) throw new LayoutRenderError(layoutFailures);
        }
      }
    } finally {
      pauseRenderedImages(false);
    }
    step('react');
    if (textEditor) {
      await document.fonts.ready;
      const spread = visible[0]?.spread;
      const path = query.get('parameter') ?? '';
      const side = query.get('page') === 'left' ? 'left' : query.get('page') === 'right' ? 'right' : undefined;
      const state = scopeSpread(spread, side);
      // A photo's caption (ctx.Caption) is typed in the same way. Its node is found among the page's caption nodes, as
      // the geometry numbers them, and it starts from the caption the template printed.
      const box = query.get('caption');
      if (box !== null) {
        const node = [...root.querySelectorAll<HTMLElement>(markedNodes)].filter((node) => !markedEdits(node).length && pageOf(node) === side)[Number(query.get('occurrence')) || 0];
        const photo = state && Object.hasOwn(state.boxes, box) ? state.boxes[box].photo : undefined;
        if (!spread || node?.dataset.caption !== box || !photo || !book.photos[photo] || query.has('readonly')) {
          throw new Error('This caption is not available for inline editing. Use Edit Caption….');
        }
        inlineTextFrame(root, node, captionParameter, book.photos[photo].caption ?? '', post, editorURL.slice(0, -1), captionKey);
        return;
      }
      const field = state && resolveEditPath(info!, state.definition, path, side, state);
      const nodes = [...root.querySelectorAll<HTMLElement>('[data-edit]')].filter((node) => node.dataset.edit === path && pageOf(node) === side);
      const node = nodes[Number(query.get('occurrence')) || 0];
      if (!spread || !node?.hasAttribute('data-inline-text') || field?.param.type !== 'string' || query.has('readonly') || textEditorOwner(info!, state?.definition ?? '', path)) {
        throw new Error('This text is not available for inline editing. Use its parameter control.');
      }
      inlineTextFrame(root, node, field.param, String(readEdit(book.project, spread, field)), post, editorURL.slice(0, -1));
      return;
    }
    if (proofScale) loadProofPhotos(root, proofScale);
    // A check or export is final only once every asynchronous picture is drawn or has failed; the editor shows
    // them as they arrive.
    const pictureFailures = present || lazy || (edit && view !== 'book') ? [] : await settleRenderedImages();
    // A replacement frame shows unchanged pictures from the cache at once, not a placeholder that redraws them.
    if ((edit && (view === 'thumbs' || view === 'book')) || present || proof) await settleRestoredImages();
    step('pictures');
    // Presentation waits for the visible crop's photos below. SVG photos elsewhere in the book use detached
    // decode proxies that Chromium may never resolve while the candidate frame is hidden.
    // The editor does not wait for drawn pictures restored from its cache, such as a map's shaded relief: their boxes
    // have their size already, and the browser decodes them as they come into view. Decoding every one of a long
    // book's large relief pictures held each edit back by a third of a second.
    // Lazy photos are the photo loader's, after the layout step.
    const images = present ? [] : decodable(root).filter((image) => !(edit && image.closest('.if-rendered-image')) && !(lazy && image.hasAttribute('data-src')));
    const decoded = await settle(images);
    step('decode');
    const message = (text: string): Issue => ({ message: text });
    const located = (spread: string, text: string): Issue => spread === coverInstance ? { message: text, ...coverLocation }
      : { message: text, spread, where: where[spreads.findIndex(({ id }) => id === spread)] };
    // A control the generated controls could hide for good is fine on a spread that also marks it as editable on
    // the page: the marked node is the way to show it again (placeControlWarnings).
    const rendered = [...root.querySelectorAll<HTMLElement>('.if-spread-container[data-spread]')].flatMap((container) => {
      const spread = spreads.find(({ id }) => id === container.dataset.spread);
      return spread ? shownLayoutStates(spread).map(({ page, state }) => ({ spread: spread.id, ...onPage(page), layout: state.definition,
        marked: new Set([...container.querySelectorAll<HTMLElement>('[data-edit]')].filter((node) => pageOf(node) === page)
          .flatMap((node) => node.dataset.edit!.split(' ').filter(Boolean))) })) : [];
    });
    const warnings: Issue[] = [
      ...placeControlWarnings(declaration, rendered).map(({ code, message: text, path, details, suggestion, spread, page }) =>
        ({ ...(spread ? located(spread, text) : message(text)), code, ...onPage(page), details: { ...details, path }, suggestion })),
      ...sourceWarnings(book.sources),
      ...(book.template.warnings ?? []).map((text) => ({ ...message(text), code: 'template-dependencies',
        suggestion: 'Rebuild the template dependencies: call rebuild_dependencies, or choose Rebuild Template Dependencies in the app.' })),
      ...parameterWarnings(template.parameters, book.project.params, 'Document').map((text) => ({ ...message(text), code: 'parameter-invalid',
        suggestion: 'Use set_parameter with scope document and an allowed value, or reset_parameter to remove the saved value.' })),
    ];
    // The template's own preview image is checked where the whole book is: the editor's book view, Book check and export.
    if (declaredData.preview && (!edit || view === 'book')) warnings.push(...await templatePreviewWarnings(declaredData.preview, chooseFormat(declaredData).format));
    // A book without spreads is valid while it is being started, but there is nothing to print yet.
    const photos = { pending: (id: string) => !!book.sources?.['photo:' + id]?.pending, resolution: newResolution(template.format.output.resolution?.min) };
    // A growing book's page count and book ends are warnings until the print export and the proof (API-023); a layout
    // that does not fit the format is an error everywhere (sequenceFindings).
    const exporting = book.mode === 'export' && !present && !check && !artwork && !inspect;
    const sequenceIssues = spreads.length ? sequenceFindings(sequence, { exporting }) : { errors: [], warnings: [] };
    warnings.push(...sequenceIssues.warnings);
    const errors: Issue[] = spreads.length ? sequenceIssues.errors : [{
      ...message('The book has no spreads yet.'), code: 'book-empty', suggestion: 'Add a spread with insert_spread, or with Add Spread in the editor.' }];
    // The preview falls back to the default format, but printing at a size nobody chose is blocked.
    if (template.unknownChoice) {
      errors.push({ ...message('The template no longer offers the format ' + book.project.format + ' saved with this book. The preview uses ' +
        template.format.label + '; choose a format in template controls.'), code: 'format-unavailable',
      details: { saved: book.project.format ?? '', used: template.format.label },
      suggestion: 'Use select_format with one of the template formats, or declare format ' + book.project.format + ' again in the template.' });
    }
    errors.push(...fileErrors(book, template.parameters, book.project.params, 'Document'));
    // Declared sites the user has not allowed (yet): a picture that fails to load from them is waiting for permission,
    // not looking at an unreachable server. Only a failing picture reports them; a book that loads nothing from the
    // sites has nothing to wait for.
    const pendingSites = pendingNetwork(declaredData.network, book.network);
    const pictureIssues = (failures: RenderedImageFailure[]): Issue[] => failures.map((failed) => ({
      ...(failed.spread ? located(failed.spread, failed.message) : message(failed.message)), code: 'rendered-image-failed',
      ...(failed.element ? { element: failed.element } : {}), ...onPage(failed.page),
      details: { label: failed.label, timedOut: failed.timedOut ? 1 : 0, ...(pendingSites.length ? { networkPending: pendingSites.join(' ') } : {}) },
      suggestion: pictureFailureSuggestion(failed, { declared: declaredData.network, allowed: book.network,
        online: typeof navigator === 'undefined' ? undefined : navigator.onLine }) }));
    errors.push(...pictureIssues(pictureFailures));
    if (!present && !lazy && !(edit && view !== 'book')) for (const note of renderedImageNotes()) {
      warnings.push({ ...(note.spread ? located(note.spread, note.message) : message(note.message)), code: note.code,
        ...(note.element ? { element: note.element } : {}), ...onPage(note.page), details: { label: note.label, ...note.details },
        suggestion: note.code === 'rendered-image-raster'
          ? 'Return SVG from draw and declare output="vector" on the <RenderedImage>, or declare output="raster" if the picture is imagery such as a satellite photo.'
          : 'Draw the picture at target.width × target.pixelRatio by target.height × target.pixelRatio pixels.' });
    }
    const photoRenderIssues = (failures: PhotoRenderFailure[]): Issue[] => failures.map(({ spread, page, box, message: text }) => ({
      ...located(spread, 'Photo box ' + box + ': its render callback failed: ' + text), code: 'photo-render-failed', ...onPage(page), box,
      suggestion: 'Fix the PhotoBox render callback so it returns markup for every crop and parameter value.' }));
    for (const sheet of spreads) for (const { page, state: spread } of shownLayoutStates(sheet)) {
      const definition = template.spreads[spread.definition];
      if (!definition) continue;
      const found = layoutStateFindings(book, definition, spread, { ...located(spread.id, ''), ...onPage(page) }, 'on ' + spread.id);
      errors.push(...found.errors);
      warnings.push(...found.warnings);
    }
    for (const [i, result] of decoded.entries()) {
      if (result.status !== 'rejected') continue;
      const source = pictureSource.get(images[i]) ?? images[i];
      const { box, page } = ownerOf(source);
      const spread = source.closest<HTMLElement>('[data-spread]')?.dataset.spread;
      const state = spread ? spreads.find(({ id }) => id === spread) : undefined;
      const photo = state && box ? scopeState(state, page)?.boxes[box]?.photo : undefined;
      errors.push({ ...(spread ? located(spread, '') : {}), message: 'Could not decode photo ' + (images[i].alt || box) + '.',
        code: 'photo-decode-failed', box, ...onPage(page), source: photo,
        suggestion: 'Replace the original with a valid JPEG, PNG, WebP, AVIF or HEIC file, or assign another photo.' });
    }
    // A cover the book has not saved is not one to check (coverUnsaved).
    const coverChecked = !!book.project.cover && !book.coverUnsaved;
    if (layoutTimes) warnings.push(...slowLayoutWarnings([...layoutTimes.values()].filter(({ spread }) => spread !== coverInstance || coverChecked), located));
    for (const { spread, page } of facingCycles) {
      warnings.push({
        ...located(spread, 'Both pages read their facing page’s layout, so neither can align to the other.'),
        code: 'facing-cycle', ...onPage(page),
        suggestion: 'Have only one page of this spread align to the facing page, or switch one side to a fixed layout.',
      });
    }
    for (const { spread, page, anchor, found } of lookups.values()) {
      warnings.push(found ? {
        ...located(spread, found + ' spreads declare anchor ' + anchor + '; this spread uses the first.'), code: 'anchor-ambiguous', ...onPage(page),
        details: { anchor, declared: found },
        suggestion: 'Give each anchor a unique ID in the layouts\' anchors(), or list them with ctx.book.anchors(' + JSON.stringify(anchor) + ').',
      } : {
        ...located(spread, 'No spread declares anchor ' + anchor + '.'), code: 'anchor-missing', ...onPage(page), details: { anchor },
        suggestion: 'Insert a spread whose layout declares anchor ' + anchor + ', or change the referenced anchor ID.',
      });
    }
    for (const { id, spread, page, text, url, kept } of index.creditConflicts ?? []) {
      warnings.push({ ...located(spread, 'This spread declares credit ' + id + ' as ' + JSON.stringify(text) + (url ? ' (' + url + ')' : '') +
        ', but an earlier spread declares it as ' + JSON.stringify(kept.text) + (kept.url ? ' (' + kept.url + ')' : '') + '; the book prints the first.'),
        code: 'credit-conflict', ...onPage(page), details: { credit: id, text, kept: kept.text },
        suggestion: 'Give credits with different text or URLs their own IDs in the layouts\' credits().' });
    }
    // A credit the book uses must be printed somewhere: a page marks what it prints with data-credits. Only a render of
    // the whole book can tell.
    if (visible.length === spreads.length) {
      const printed = new Set([...root.querySelectorAll<HTMLElement>('[data-credits]')].flatMap((node) => (node.dataset.credits ?? '').split(/\s+/)));
      for (const credit of index.credits ?? []) {
        if (printed.has(credit.id)) continue;
        // Pages as runs, such as 2–5, 8.
        const runs = credit.pages.reduce<[number, number][]>((list, page) => {
          const last = list[list.length - 1];
          if (last && page === last[1] + 1) last[1] = page; else list.push([page, page]);
          return list;
        }, []).map(([first, last]) => first === last ? String(first) : first + '–' + last).join(', ');
        warnings.push({ ...located(credit.spreads[0], 'The book uses ' + credit.text + ' (' + (credit.pages.length > 1 ? 'pages ' : 'page ') +
          runs + '), but no page prints this credit.'), code: 'credit-unprinted',
          details: { credit: credit.id, text: credit.text, pages: credit.pages.join(' ') },
          suggestion: 'Add a spread whose layout prints the book\'s credits (ctx.book.credits, marked with data-credits), or remove what needs the credit.' });
      }
    }
    for (const family of fontFailures()) {
      errors.push({ ...message('Font ' + family + ' could not be loaded; text using it renders with a fallback font.'), code: 'font-load-failed',
        details: { family }, suggestion: 'Check the @font-face src path in the template CSS and that the font file exists inside template/.' });
    }
    step('findings');
    const containers = [...root.querySelectorAll<HTMLElement>('.if-spread-container')].filter(({ dataset }) => dataset.spread !== coverInstance);
    const layouts = new Map(visible.map(({ spread, i }, n) => {
      try { return [spread.id, validateSpread(containers[n], spread, template, format, where[i], warnings, errors, photos)] as const; }
      catch (error) {
        if (edit) throw error;
        layoutFailures.set(spread.id, failure(error));
        return [spread.id, undefined] as const;
      }
    }));
    if (layoutFailures.size) throw new LayoutRenderError(layoutFailures);
    const validated = layouts as Map<string, NonNullable<ReturnType<typeof validateSpread>>>;
    // The cover's findings join the book view's, which is the editor's live Book check, once the book has a saved cover: a
    // format that offers one does not make a book without it wrong, and the empty cover the frame completes for it
    // (coverUnsaved) is not one to check. Exporting the cover still checks it, and refuses without a layout.
    const coverContainer = root.querySelector<HTMLElement>('.if-spread-container[data-spread="' + coverInstance + '"]');
    if (covered && covers && coverContainer && view === 'book' && coverChecked) {
      for (const found of [coverPlanFindings(book, covers, covered, sequence, false), coverSheetFindings(book, covers, covered, coverContainer, photos, coverTexts)]) {
        errors.push(...found.errors);
        warnings.push(...found.warnings);
      }
    } else if (covers && coverContainer) flowCoverTexts(covers, book, coverTexts, coverTextBoxes(coverContainer), [], []);
    step('validate');
    for (const [source, chain] of activeChains) flowText(template, book, source, chain, (spread) => validated.get(spread)!.boxes, located, errors, warnings);
    // Reported after text flow so impure calls made inside a composition are included alongside layout renders.
    for (const { api, spread, page } of guards?.calls ?? []) {
      errors.push({ ...(spread ? located(spread, impureMessage(api)) : message(impureMessage(api, false))), code: 'render-impure', ...onPage(page),
        details: { api }, suggestion: spread ? impureSuggestion : unlocatedImpureSuggestion });
    }
    step('flow');
    const minimum = template.format.output.minTextSize;
    for (const [spread, { sheet }] of present ? [] : validated) {
      const { trim, bleed, safe } = format;
      const pages = sheetPages(format);
      warnings.push(...sheetTextFindings(sheet, format.spreadWidth, minimum && toMillimeters(minimum), (x) => {
        const page = pages.find(({ trimX }) => x < trimX + trim.width) ?? pages.at(-1)!;
        return { x: page.trimX + page.safeLeft, y: bleed.top + safe.top,
          width: trim.width - page.safeLeft - page.safeRight, height: trim.height - safe.top - safe.bottom };
      }, located(spread, '')));
    }
    step('text-checks');
    const sheets = [...validated.values()].map(({ sheet }) => sheet);
    let inspection: ElementInspection | undefined;
    if (inspect) {
      const index = spreads.findIndex(({ id }) => id === inspect.spread);
      if (index < 0) throw new PreviewError('spread-not-found', 'Spread ' + inspect.spread + ' does not exist in this book.');
      inspection = inspectElements(sheets[index], spreads[index], template, format, inspect, book.photos);
    }
    if (edit) {
      // A capture lays out and paints the sheets it names alone. The book's other spreads stay only long enough for its
      // texts to flow as they do in the full render (text flow above measured them at their natural size).
      if (captured) for (const container of root.querySelectorAll<HTMLElement>('.if-spread-container')) {
        const id = container.dataset.spread;
        if (id && id !== coverInstance && !capturedIds.has(id)) container.remove();
      }
      const laidOut: LaidSheet[] = [...validated].filter(([spread]) => !captured || capturedIds.has(spread))
        .map(([spread, { sheet }]) => ({ spread, sheet }));
      const coverDrawn = coverContainer?.querySelector<HTMLElement>('.if-cover-sheet');
      if (covered && coverDrawn && (!coverHidden || captured || bookStatusMode)) laidOut.unshift({
        spread: coverInstance, sheet: coverDrawn, widthMm: covered.cover.geometry.sheet.width, heightMm: covered.cover.geometry.sheet.height,
      });
      if (bookStatusMode) {
        await document.fonts.ready;
        window.imageflowSheetMetadata = laidOut.map((entry) => measureSheetMetadata(entry, format));
      } else {
        setGrid = layoutBook(root, laidOut, view, format, grid, captured);
      }
    }
    step('layout');
    if (present) await renderPresentation(root, sheets, spreads, sequence, format, presentationStart, query.has('replacement'), book.pictureCache === false);
    else if (captured) {
      // Draw every picture of the named sheets, wait for them and the photos, then paint the capture sentinel below the
      // laid-out sheets in the same frame. The app crops the sheets once the sentinel shows the frame is this render's.
      await finishLayoutPreviews(root);
    }
    else if (lazy && !bookStatusMode) {
      const load = photoLoader(root, () => onScreen);
      let timer: ReturnType<typeof setTimeout> | undefined;
      onScreenChange = () => { timer ??= setTimeout(() => { timer = undefined; load(); }, 16); };
      // Wait for photos near the viewport so replacements show their artwork as soon as they swap in.
      await Promise.allSettled(load().map((img) => img.decode()));
    }
    else if (artwork && 'picker' in artwork.target) {
      if (book.fixture) throw new PreviewError('invalid-preview-request', 'Fixture artwork is only available as a labelled contact sheet.');
      const { frame, metadata } = await renderPickerArtwork(book, template, artwork.target, Math.min(artwork.maxEdge, pickerWidth));
      const sentinel = parseSentinel(query.get('sentinel'));
      frame.dataset.previewArtwork = query.get('sentinel') ?? '';
      if (sentinel) paintSentinel(sentinel, metadata.height);
      window.imageflowPreview = { state: 'ready', metadata };
    } else if (artwork) {
      const { frame, metadata } = renderArtwork(root, sheets, spreads, sequence, format, artwork, book.fixture);
      const sentinel = parseSentinel(query.get('sentinel'));
      frame.dataset.previewArtwork = query.get('sentinel') ?? '';
      if (sentinel) paintSentinel(sentinel, metadata.height);
      await settle(decodable(frame));
      window.imageflowPreview = { state: 'ready', metadata };
    } else if (proof) {
      makeProofPages(root, sheets, sequence, format, spreads, where, errors, proof);
      await Promise.allSettled([...document.querySelectorAll<HTMLElement>('.if-proof-page')].flatMap((page) => decodable(page)).map((img) => img.decode()));
    } else if (!check && !bookStatusMode) {
      makePrintPages(root, sheets, sequence, format);
      await Promise.allSettled([...document.querySelectorAll<HTMLElement>('.if-print-page')].flatMap((page) => decodable(page)).map((img) => img.decode()));
    }
    const units: { side: PrintSide; spread: string; where: string }[] = sequence.spreads.flatMap(({ sides }, i) =>
      sides.map((side) => ({ side, spread: spreads[i].id, where: where[i] })));
    step('output');
    if (isRefit()) await afterPaint();
    publish({
      state: 'ready', template: info!, pages: sequence.count, units, errors, warnings: withoutReported(warnings, errors),
      // The app and agents keep reading `parts`; `partCount` is the template API's name.
      flow: Object.fromEntries(Object.entries(positions).map(([key, { meta: _meta, partCount, ...position }]) => [key, { ...position, parts: partCount }])), anchors: index.anchors, titles, photoResolution: photos.resolution,
      ...(inspection ? { inspection } : {}),
    });
    // Then the pictures of the other spreads, out of sight (activeSpreads above).
    if (lazy) setTimeout(activateAllRenderedImages, 0);
    // The editor's book view does not wait for its pictures. It reports them to the live Book check as they start,
    // finish or fail, so a map that failed on the page is never missing from the check.
    if (bookStatusMode) {
      const updates: { pending: number; errors: Issue[] }[] = [];
      let waiter: ((value: { pending: number; errors: Issue[] } | null) => void) | undefined;
      const emit = (update: { pending: number; errors: Issue[] }) => {
        if (waiter) { const next = waiter; waiter = undefined; next(update); }
        else updates.push(update);
      };
      const nextPictures = () => updates.length ? Promise.resolve(updates.shift()!)
        : new Promise<{ pending: number; errors: Issue[] } | null>((resolve) => { waiter = resolve; });
      window.imageflowNextPictures = nextPictures;
      let queued = false;
      let reportTimer: ReturnType<typeof setTimeout> | undefined;
      const report = () => {
        if (queued) return;
        queued = true;
        reportTimer = setTimeout(() => {
          queued = false;
          const { pending, failures } = renderedImageState();
          emit({ pending, errors: [...pictureIssues(failures), ...photoRenderIssues(currentPhotoRenderFailures())] });
        }, 50);
      };
      const stopWatch = watchRenderedImages(report);
      const stopPhotoWatch = watchPhotoRenderFailures(report);
      stopStatusPictures = () => {
        stopWatch();
        stopPhotoWatch();
        if (reportTimer) clearTimeout(reportTimer);
        if (waiter) { const next = waiter; waiter = undefined; next(null); }
        if (window.imageflowNextPictures === nextPictures) window.imageflowNextPictures = undefined;
      };
      // Run custom PhotoBox render callbacks inside their PhotoRenderBoundary so crashing callbacks reach Book Check
      // even though book-status skips the viewport photo loader for ordinary screen photos.
      for (const box of root.querySelectorAll<HTMLElement>('[data-photo-render="custom"]')) {
        box.dispatchEvent(new CustomEvent(photoNearEvent, { detail: true }));
      }
      report();
    } else if (edit && view === 'book' && window.parent !== window) {
      let queued = false;
      const report = () => {
        if (queued) return;
        queued = true;
        setTimeout(() => {
          queued = false;
          const { pending, failures } = renderedImageState();
          post({ type: 'pictures', pending, errors: [...pictureIssues(failures), ...photoRenderIssues(currentPhotoRenderFailures())] });
        }, 50);
      };
      watchRenderedImages(report);
      watchPhotoRenderFailures(report);
      report();
    }
    }
    await runMainRender(book);
    if (book.mode === 'edit' && query.get('view') === 'book-status' && window.parent === window) {
      const publishError = (error: unknown) => {
        const message = error instanceof Error ? error.message : 'The template could not be rendered.';
        if (error instanceof PreviewError) window.imageflowPreview = { state: 'error', code: error.code };
        root.hidden = true;
        const layoutFailures = error instanceof LayoutRenderError ? [...error.failures].map(([spread, details]) => ({ spread, ...details }))
          : error instanceof SpreadError ? [{ spread: error.spread, ...failure(error) }] : undefined;
        publish({ state: 'error', message, template: info,
          ...(layoutFailures ? { layoutFailures } : error instanceof DeclarationError ? { declarationIssues: error.issues }
            : error instanceof PreviewError ? {} : { stack: failure(error).stack }) });
      };
      let statusQueue: Promise<void> = Promise.resolve();
      let statusGeneration = 0;
      window.imageflowRunBookStatus = (nextBook: RenderProject, revisionId: string) => {
        const my = ++statusGeneration;
        const run = statusQueue.then(async () => {
          if (my !== statusGeneration) return { status: { state: 'error' as const, message: 'Superseded.' }, superseded: true as const };
          resetRenderReady();
          window.imageflowSheetMetadata = undefined;
          try {
            await runMainRender(nextBook, revisionId);
          } catch (error) {
            publishError(error);
          }
          if (my !== statusGeneration) return { status: { state: 'error' as const, message: 'Superseded.' }, superseded: true as const };
          return { status: window.imageflowRenderStatus!, sheets: window.imageflowSheetMetadata };
        });
        statusQueue = run.then(() => {}, () => {});
        return run;
      };
    }

  } catch (error) {
    const message = error instanceof Error ? error.message : 'The template could not be rendered.';
    if (error instanceof PreviewError) window.imageflowPreview = { state: 'error', code: error.code };
    root.hidden = true;
    const layoutFailures = error instanceof LayoutRenderError ? [...error.failures].map(([spread, details]) => ({ spread, ...details }))
      : error instanceof SpreadError ? [{ spread: error.spread, ...failure(error) }] : undefined;
    publish({ state: 'error', message, template: info,
      ...(layoutFailures ? { layoutFailures } : error instanceof DeclarationError ? { declarationIssues: error.issues }
        : error instanceof PreviewError ? {} : { stack: failure(error).stack }) });
  }
}
