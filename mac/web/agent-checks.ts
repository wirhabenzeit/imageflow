// What the app does for the `check_book` tool of agents besides drawing: which pages it draws, what it says of them, and the synthetic books of layout fixtures.
// It is the code of the Electron app (desktop/check.ts, desktop/authoring-service.ts, desktop/fixtures.ts and the modules of src/ they use), so that both answer alike.
// build.mjs bundles it without anything of Node, and mac/Sources/AgentTools/CheckScript.swift runs it in JavaScriptCore. No template code runs there.
//
// A check is a generator. Each step asks the app for one thing (`Ask`), and the app goes on with its answer (`Answer`), until the check is done.
import type { AuthoringDiagnostic } from '../../src/authoring';
import type { AuthoringCheckResult, FixtureCellReport, FixtureReport } from '../../src/authoring-check';
import { awayDiagnostics, takeAway, withoutReported } from '../../src/away-originals';
import { checkPanel } from '../../src/check-panel';
import { declarationDiagnostics, emptyBoxes, issueDiagnostic, layoutFailureDiagnostics, renderDiagnostics } from '../../src/check-report';
import type { Issue, RenderStatus, TemplateInfo } from '../../src/desktop';
import { exportErrorList, foundText } from '../../src/export-errors';
import { coverFixturePlan, FixtureError, fixtureCases, fixtureFits, fixtureLimits, planFixtures } from '../../src/fixtures';
import type { FixtureCell, FixtureRequest, FixtureValues } from '../../src/fixtures';
import type { InspectionRequest } from '../../src/inspection';
import { inspectionPrints, mergeResolution } from '../../src/photo-resolution';
import { PreviewError, spreadByPrefix } from '../../src/preview';
import type { PreviewMetadata, PreviewRequest } from '../../src/preview';
import type { FixtureMarking, PhotoIndex, Project, RenderProject } from '../../src/project';
import type { SourceStatus } from '../../src/source-locations';
import { compactDiagnostics, compactFixtures, compactRender } from '../../desktop/authoring-service';
import { cellReport, fixtureDraft, fixtureFindings, fixtureNotEvaluated, mergeFormatFindings } from '../../desktop/fixtures';
import type { FixtureAssets } from '../../desktop/fixtures';
import type { OpenProject } from '../../desktop/project';

type ReadyStatus = Extract<RenderStatus, { state: 'ready' }>;
/** A book besides the one that is checked: its two manifests, and the texts and files it has beside those of the open one, by path. */
type DrawnBook = { project: Project; photoIndex: PhotoIndex; documents: Record<string, string>; fixture?: FixtureMarking };
/** A page of the render app. `request`: an image is to be taken of it. */
type Page = { view: 'check' | 'cover-check' | 'artwork' | 'cover-artwork'; request?: PreviewRequest; inspect?: InspectionRequest };
type Ask = { draw: Page; book?: DrawnBook } | { sourceMap: true };
/** `picture` is the number of the image that the app keeps; `problem` says why it has none. `failure`: there is no status either. */
type Answer = { status?: RenderStatus; preview?: Window['imageflowPreview']; sources?: Record<string, SourceStatus>; picture?: number; problem?: string;
  failure?: { code: 'render-failed' | 'render-timeout'; message: string }; sourceMap?: string };
type Run<Value> = Generator<Ask, Value, Answer>;

type Image = PreviewMetadata & { mimeType: 'image/png' | 'image/jpeg'; picture: number; draft?: true; fixture?: true };
type Report = Omit<AuthoringCheckResult, 'image' | 'revision'> & { image?: Image };
type CheckRequest = { preview?: PreviewRequest; inspect?: InspectionRequest; cover?: boolean };
type Subject = { project: Project; book?: DrawnBook; mark?: 'draft' | 'fixture' };

/** A call that could not be done, with the code agents get. */
class ToolError extends Error { constructor(readonly code: string, message: string) { super(message); } }

// MARK: Drawing (`withRenderedBook` of desktop/preview.ts, and the render of `checkOpenBook` in desktop/document-session.ts)

type Drawn = { status: ReadyStatus; sources?: Record<string, SourceStatus>; image?: Image };
function* draw(page: Page, book: DrawnBook | undefined): Run<Drawn> {
  const { status, preview, sources, picture, problem, failure } = yield { draw: page, ...(book ? { book } : {}) };
  if (failure || !status) throw new PreviewError(failure?.code ?? 'render-failed', failure?.message ?? 'The book renderer stopped before it was ready.');
  if (status.state === 'error') {
    throw new PreviewError(preview?.state === 'error' ? preview.code : 'render-failed', status.message,
      { template: status.template, failure: { layoutFailures: status.layoutFailures, declarationIssues: status.declarationIssues, stack: status.stack } });
  }
  if (!page.request) return { status, sources };
  if (preview?.state !== 'ready') throw new PreviewError('preview-capture-failed', 'The renderer did not produce the requested artwork.');
  if (picture === undefined) throw new PreviewError('preview-capture-failed', problem ?? 'ImageFlow could not capture the rendered artwork.');
  return { status, sources, image: { ...preview.metadata, mimeType: page.request.format === 'jpeg' ? 'image/jpeg' : 'image/png', picture } };
}

function* render(book: DrawnBook | undefined, preview: PreviewRequest | undefined, inspect: InspectionRequest | undefined, cover: boolean): Run<Drawn> {
  if (book?.fixture?.coverPages !== undefined) return yield* draw({ view: 'cover-check' }, book);
  const coverPreview = preview && 'cover' in preview.target ? preview : undefined, interiorPreview = coverPreview ? undefined : preview;
  const coverInspect = inspect?.cover ? inspect : undefined, interiorInspect = coverInspect ? undefined : inspect;
  const needsCover = cover || coverPreview || coverInspect;
  const interior = interiorPreview ? yield* draw({ view: 'artwork', request: interiorPreview, inspect: interiorInspect }, book)
    : !needsCover || interiorInspect ? yield* draw({ view: 'check', inspect: interiorInspect }, book) : undefined;
  if (!needsCover) return interior!;
  const checked = coverPreview ? yield* draw({ view: 'cover-artwork', request: coverPreview, inspect: coverInspect }, book) : yield* draw({ view: 'cover-check', inspect: coverInspect }, book);
  if (!interior) return checked;
  const [inner, outer] = [interior.status, checked.status];
  return { sources: interior.sources, image: checked.image ?? interior.image, status: { ...inner, cover: outer.cover, errors: [...inner.errors, ...outer.errors],
    warnings: withoutReported([...inner.warnings, ...outer.warnings], outer.errors), inspection: outer.inspection ?? inner.inspection,
    photoResolution: mergeResolution(inner.photoResolution, outer.photoResolution) } };
}

// MARK: One check (`checkProject` of desktop/check.ts, from the point where the template is compiled)

function* check({ project, book, mark }: Subject, request: CheckRequest): Run<Report> {
  const checks: Report['checks'] = { bundle: 'passed', declarations: 'not-run', layout: 'not-run', typescript: 'not-run', fixtures: 'not-run', print: 'not-run' };
  try {
    let { preview, inspect } = request;
    // Looked up before anything is drawn: a wrong spread costs no render of the book.
    const ids = project.spreads.map(({ id }) => id);
    if (preview && 'spread' in preview.target) preview = { ...preview, target: { ...preview.target, spread: spreadByPrefix(ids, preview.target.spread) } };
    if (preview && 'spreads' in preview.target) preview = { ...preview, target: { ...preview.target, spreads: preview.target.spreads.map((id) => spreadByPrefix(ids, id)) } };
    if (inspect?.spread) inspect = { ...inspect, spread: spreadByPrefix(ids, inspect.spread) };
    const { status, sources, image } = yield* render(book, preview, inspect, !!request.cover);
    return { state: 'ready', diagnostics: renderDiagnostics(status, { project, sources }), checks: { ...checks, declarations: 'passed', layout: 'completed' }, render: status,
      ...(image ? { image: { ...image, ...(mark ? { [mark]: true as const } : {}) } } : {}) };
  } catch (error) {
    const known = error instanceof PreviewError ? error : undefined, failure = known?.failure;
    const isPreviewFailure = !!known && ['invalid-preview-request', 'spread-not-found', 'preview-target-not-found', 'preview-capture-failed', 'cover-unavailable'].includes(known.code);
    checks.layout = isPreviewFailure ? known.code === 'preview-capture-failed' ? 'completed' : 'not-run' : 'failed';
    if (known?.template) checks.declarations = 'passed';
    const report = (diagnostics: AuthoringDiagnostic[]): Report => ({ state: 'error', diagnostics, checks, ...(known?.template ? { template: known.template } : {}) });
    if (failure?.declarationIssues) {
      checks.declarations = 'failed';
      return report(declarationDiagnostics(failure.declarationIssues));
    }
    const places = failure?.layoutFailures || failure?.stack ? readSourceMap((yield { sourceMap: true }).sourceMap) : undefined;
    if (failure?.layoutFailures) return report(layoutFailureDiagnostics(failure.layoutFailures, (stack) => templateLocation(stack, places)));
    const at = templateLocation(failure?.stack, places);
    return report([{ code: known?.code ?? 'authoring-check-failed', stage: isPreviewFailure ? 'preview' : 'render', severity: 'error',
      message: error instanceof Error ? error.message : String(error), ...(at ? { location: at } : {}) }]);
  }
}

// MARK: Where in the template (desktop/source-location.ts, whose `SourceMap` is Node's)

type Places = { sources: string[]; lines: [column: number, source: number, line: number, column: number][][] };
function readSourceMap(text: string | undefined): Places | undefined {
  if (!text) return undefined;
  try {
    const { sources, mappings } = JSON.parse(text) as { sources: string[]; mappings: string };
    const digits = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    let source = 0, line = 0, column = 0;
    return { sources, lines: mappings.split(';').map((segments) => {
      let generated = 0;
      return segments.split(',').filter(Boolean).flatMap((segment) => {
        const values: number[] = [];
        for (let i = 0, value = 0, shift = 0; i < segment.length; i++) {
          const digit = digits.indexOf(segment[i]);
          value += (digit & 31) * 2 ** shift;
          if (digit & 32) { shift += 5; continue; }
          values.push(value & 1 ? -Math.floor(value / 2) : Math.floor(value / 2));
          value = shift = 0;
        }
        generated += values[0];
        if (values.length < 4) return [];
        source += values[1]; line += values[2]; column += values[3];
        return [[generated, source, line, column] as Places['lines'][number][number]];
      });
    }) };
  } catch { return undefined; }
}
function templateLocation(stack: string | undefined, places: Places | undefined) {
  if (!stack || !places) return undefined;
  for (const frame of stack.matchAll(/\/template\/template\.js:(\d+):(\d+)/g)) {
    const entry = places.lines[Number(frame[1]) - 1]?.findLast(([column]) => column <= Number(frame[2]) - 1), source = entry && places.sources[entry[1]]?.replace(/^file:\/\//, '');
    if (!source || source.includes(':') || source.startsWith('/')) continue;
    const parts: string[] = ['template'];
    for (const part of source.split('/')) { if (part === '..') parts.pop(); else if (part !== '.') parts.push(part); }
    if (parts[0] === 'template' && parts.length > 1) return { path: parts.join('/'), line: entry[2] + 1, column: entry[3] + 1 };
  }
  return undefined;
}

// MARK: Fixtures (`fixtureCheck` of desktop/authoring-service.ts)

const fixtureBudgetMs = 60_000;
const assets = { landscape: { title: 'Synthetic landscape photo (3:2)', altText: 'Synthetic landscape photo (3:2)' },
  portrait: { title: 'Synthetic portrait photo (2:3)', altText: 'Synthetic portrait photo (2:3)' } } as FixtureAssets;

/** The synthetic book of these fixtures. The app has its two photos. */
function fixtureBook(saved: { project: Project; photoIndex: PhotoIndex }, template: TemplateInfo, format: string, cells: FixtureCell[], values: FixtureValues | undefined, coverPages?: number): Subject {
  const open = { ...saved, files: {}, texts: {}, photos: new Map(), cache: '' } as unknown as OpenProject;
  const { project, photoIndex, texts, files, fixture } = fixtureDraft(template, format, cells, assets, undefined, coverPages, values)(open).book;
  const pathOf = (entry: unknown) => typeof entry === 'string' ? entry : (entry as { path: string }).path;
  const documents = Object.fromEntries([...Object.entries(texts).map(([id, text]) => [pathOf(project.texts![id]), text]),
    ...Object.entries(files).map(([id, { text }]) => [pathOf(project.files![id]), text ?? ''])]);
  return { project, book: { project, photoIndex, documents, fixture }, mark: 'fixture' };
}
const planned = <Plan>(plan: () => Plan): Plan => {
  try { return plan(); } catch (error) { throw error instanceof FixtureError ? new ToolError(error.code, error.message) : error; }
};

function* coverFixtures(base: Report, template: TemplateInfo, saved: { project: Project; photoIndex: PhotoIndex }, request: FixtureRequest, started: number): Run<Report> {
  const { cover, cases = [...fixtureCases] } = request;
  const { format, cells, skipped, values } = planned(() => coverFixturePlan(template, cover!, cases, request));
  const results: FixtureCellReport[] = [], diagnostics: FixtureReport['diagnostics'] = [];
  let failed = 0, notIsolated = 0;
  for (const cell of cells) {
    if (Date.now() - started >= fixtureBudgetMs) {
      notIsolated++;
      results.push({ ...cellReport(cell, format, []), state: 'not-isolated', message: 'The fixture time budget ran out.' });
      continue;
    }
    const result = yield* check(fixtureBook(saved, template, format, [cell], values, cover!.pages), {});
    const own = result.diagnostics.filter(({ code }) => code !== 'photo-resolution-low').map((finding) => ({ ...finding,
      location: { ...finding.location, cover: true as const, where: 'Fixture · ' + cell.label }, fixture: { layout: cell.layout, case: cell.case, format } }));
    diagnostics.push(...own);
    const summary = cellReport(cell, format, own);
    if (result.state === 'error') failed++;
    results.push(result.state === 'error' ? { ...summary, state: 'failed' } : summary);
  }
  return { ...base, checks: { ...base.checks, fixtures: !cells.length ? 'not-run' : notIsolated ? 'failed' : 'completed' },
    fixtures: { cover: { interiorPages: cover!.pages }, synthetic: true, committed: false, revision: null,
      matrix: { layouts: [cover!.layout], formats: [format], cases, ...values },
      coverage: { planned: cells.length, rendered: cells.length - failed - notIsolated, failed, notIsolated, skipped },
      cells: results, diagnostics: diagnostics.slice(0, fixtureLimits.diagnostics), diagnosticsTruncated: diagnostics.length > fixtureLimits.diagnostics,
      notEvaluated: ['Interior layout and page sequence.', 'Photo resolution with the book’s actual originals.', 'Print preflight.'] } };
}

function* fixtures(base: Report, template: TemplateInfo, saved: { project: Project; photoIndex: PhotoIndex }, request: FixtureRequest): Run<Report> {
  const started = Date.now();
  if (request.cover) return yield* coverFixtures(base, template, saved, request, started);
  const plan = planned(() => planFixtures(template, request));
  const reports: FixtureCellReport[] = [], findings: FixtureReport['diagnostics'] = [], skipped = [...plan.skipped], formats: string[] = [];
  let image: Image | undefined, renders = 0;
  for (const format of plan.formats) {
    if (!plan.cells.length) break;
    if (Date.now() - started >= fixtureBudgetMs) {
      skipped.push({ format, reason: 'The fixture time budget ran out before this format; check it separately.' });
      continue;
    }
    formats.push(format);
    const fitting = plan.cells.filter((cell) => fixtureFits(template, cell.layout, format));
    const wanted = plan.preview?.printFormat === format ? plan.preview : undefined;
    const preview = wanted && { ...wanted, cells: wanted.cells.filter((cell) => fitting.some(({ spread }) => spread === cell.spread)) };
    const sheet = (cells: FixtureCell[]): CheckRequest => preview && cells.length ? { preview: { target: { spreads: cells.map(({ spread }) => spread), columns: preview.columns },
      bounds: preview.bounds, maxEdge: preview.maxEdge, format: preview.format, guides: preview.guides, labels: preview.labels } } : {};
    const outcome = new Map<string, FixtureCellReport>();
    // `isolating` is the reason recorded for these fixtures if the budget runs out before an isolation render starts.
    const run = function* (cells: FixtureCell[], shown?: FixtureCell[], isolating?: string): Run<void> {
      if (!cells.length) return;
      if (isolating !== undefined) {
        if (renders >= fixtureLimits.isolationRenders || Date.now() - started >= fixtureBudgetMs) {
          for (const cell of cells) outcome.set(cell.spread, { ...cellReport(cell, format, []), state: 'not-isolated', message: isolating });
          return;
        }
        renders++;
      }
      const result = yield* check(fixtureBook(saved, template, format, cells, plan.values), sheet(shown ?? []));
      if (result.state === 'ready') {
        const found = fixtureFindings(result.diagnostics, cells, format);
        findings.push(...found);
        for (const cell of cells) outcome.set(cell.spread, cellReport(cell, format, found));
        if (result.image) image = result.image;
        return;
      }
      const failures = fixtureFindings(result.diagnostics.filter(({ code }) => code === 'layout-render-failed'), cells, format);
      if (failures.length) {
        findings.push(...failures);
        const failed = new Map(failures.map((finding) => [finding.fixture.layout + '/' + finding.fixture.case, finding.message]));
        for (const cell of cells) {
          const message = failed.get(cell.layout + '/' + cell.case);
          if (message !== undefined) outcome.set(cell.spread, { ...cellReport(cell, format, failures), state: 'failed', message });
        }
        const rest = cells.filter(({ spread }) => !outcome.has(spread));
        return yield* run(rest, shown?.filter((cell) => rest.includes(cell)), 'Rendered together with a failing fixture; the isolation budget ran out.');
      }
      // The fixture book failed without naming a layout, for example in anchors(): bisect within the budget.
      const message = result.diagnostics[0]?.message ?? 'The fixture book could not be rendered.';
      if (cells.length === 1) {
        const [cell] = cells;
        outcome.set(cell.spread, { ...cellReport(cell, format, []), state: 'failed', errors: 1, codes: ['fixture-render-failed'], message });
        findings.push({ code: 'fixture-render-failed', stage: 'render', severity: 'error', message, location: { where: 'Fixture · ' + cell.label },
          fixture: { layout: cell.layout, case: cell.case, format } });
        return;
      }
      const reason = 'A fixture book containing this fixture failed and the isolation budget ran out: ' + message, half = Math.ceil(cells.length / 2);
      yield* run(cells.slice(0, half), undefined, reason);
      yield* run(cells.slice(half), undefined, reason);
    };
    yield* run(fitting, preview?.cells);
    // An image is still useful when isolation removed failing fixtures from the requested sheet.
    const shown = preview?.cells.filter(({ spread }) => ['passed', 'warnings', 'errors'].includes(outcome.get(spread)?.state ?? ''));
    if (preview && !image && shown?.length && Date.now() - started < fixtureBudgetMs) {
      const result = yield* check(fixtureBook(saved, template, format, shown, plan.values), sheet(shown));
      if (result.state === 'ready' && result.image) image = result.image;
    }
    reports.push(...fitting.map((cell) => outcome.get(cell.spread)!));
  }
  const count = (state: FixtureCellReport['state']) => reports.filter((report) => report.state === state).length, listed = mergeFormatFindings(findings);
  return { ...base, ...(image ? { image } : {}),
    checks: { ...base.checks, fixtures: !reports.length ? 'not-run' : count('not-isolated') ? 'failed' : 'completed' },
    fixtures: { synthetic: true, committed: false, revision: null, matrix: { layouts: plan.layouts, formats, cases: plan.cases, ...plan.values },
      coverage: { planned: reports.length, rendered: reports.length - count('failed') - count('not-isolated'), failed: count('failed'), notIsolated: count('not-isolated'), skipped },
      cells: reports, diagnostics: listed.slice(0, fixtureLimits.diagnostics), diagnosticsTruncated: listed.length > fixtureLimits.diagnostics, notEvaluated: fixtureNotEvaluated } };
}

// MARK: A call of the tool (`check_book` in `dispatch` of desktop/authoring-service.ts)

/** `project` and `photoIndex` are the book that is drawn: with `draft`, the saved one after its operations, whose `$ref`s are `references`. */
type Call = { project: Project; photoIndex: PhotoIndex; request: CheckRequest & { fixtures?: FixtureRequest; include?: string[]; includeTemplate?: boolean };
  draft?: { references: Record<string, string>; summary: { applied: boolean; affectedSpreads?: string[] } };
  /** What a check of the very same book has found, for the fixtures. */
  baseline?: Report;
  /** The sizes of the originals, as far as their sources say. */
  sizes?: Record<string, { width: number; height: number }> };
/** `reply` lacks what the app adds: the revision, what the types are, and the image's data. `baseline` is there for a check that later calls can be answered from, with its `findings` as they are given to agents. */
type Done = { reply: Record<string, unknown>; baseline?: Report; findings?: AuthoringDiagnostic[] };

// What a check reports when it could not be made as asked: the call's own failure.
const checkFailures: Record<string, string> = { 'invalid-preview-request': 'INVALID_PREVIEW_REQUEST', 'spread-not-found': 'SPREAD_NOT_FOUND', 'preview-target-not-found': 'PREVIEW_TARGET_NOT_FOUND',
  'preview-capture-failed': 'PREVIEW_CAPTURE_FAILED', 'cover-unavailable': 'COVER_UNAVAILABLE' };

function* answer({ project, photoIndex, request, draft, baseline, sizes = {} }: Call): Run<Done> {
  const resolve = (reference: string) => {
    if (!draft || !reference.startsWith('$')) return reference;
    const resolved = draft.references[reference.slice(1)];
    if (!resolved) throw new ToolError('REFERENCE_NOT_FOUND', 'The draft defines no batch reference ' + reference + '.');
    return resolved;
  };
  let { preview, inspect } = request;
  if (preview && 'spread' in preview.target) preview = { ...preview, target: { ...preview.target, spread: resolve(preview.target.spread) } };
  if (preview && 'spreads' in preview.target) preview = { ...preview, target: { ...preview.target, spreads: preview.target.spreads.map(resolve) } };
  if (inspect?.spread) inspect = { ...inspect, spread: resolve(inspect.spread) };
  const isCover = !!(request.cover || (preview && 'cover' in preview.target) || inspect?.cover);
  let report = request.fixtures && baseline ? baseline : yield* check({ project, ...(draft ? { mark: 'draft' as const } : {}) }, { preview, inspect, cover: request.cover });
  const { image: _image, ...known } = report;
  const isLasting = report.state === 'ready' && !draft && !isCover && !inspect;
  const template = report.render?.template ?? report.template;
  if (request.fixtures && template) report = yield* fixtures(report, template, { project, photoIndex }, request.fixtures);
  const failure = report.state === 'error' ? report.diagnostics.find(({ code }) => Object.hasOwn(checkFailures, code)) : undefined;
  if (failure) throw new ToolError(checkFailures[failure.code], failure.message);

  const diagnostics = compactDiagnostics(report.diagnostics, !!request.include?.includes('occurrences'));
  const inspection = report.render?.inspection && inspectionPrints(report.render.inspection, (id) => Object.hasOwn(sizes, id) ? sizes[id] : undefined);
  const drawn = report.render && inspection ? { ...report.render, inspection } : report.render;
  const { template: _template, render: _render, ...rest } = report;
  const reply = request.includeTemplate ? { ...report, diagnostics, ...(drawn ? { render: drawn } : {}) }
    : { ...rest, diagnostics, ...(report.fixtures ? { fixtures: compactFixtures(report.fixtures) } : {}),
      ...(drawn ? { render: compactRender(drawn, { image: report.image, draft: draft?.summary }, request) } : {}) };
  return { reply, ...(isLasting ? { baseline: known, findings: compactDiagnostics(known.diagnostics) } : {}) };
}

// MARK: For the app

type Step = { ask: Ask } | { done: Done } | { error: { code: string; message: string } };
let running: Run<Done> | undefined;
function step(next: () => IteratorResult<Ask, Done>): Step {
  try {
    const { done, value } = next();
    return done ? { done: value } : { ask: value };
  } catch (error) {
    return { error: { code: error instanceof ToolError ? error.code : 'AUTHORING_FAILED', message: error instanceof Error ? error.message : String(error) } };
  }
}
const functions = {
  begin(call: Call) { const run = running = answer(call); return step(() => run.next()); },
  next(given: Answer) { return step(() => running!.next(given)); },
  /** What the question before an export with errors lists, and what is said of one that was saved (src/export-errors.ts). */
  exportErrors: (errors: Issue[]) => exportErrorList(errors),
  exportFound: ({ kind, ...found }: { errors: Issue[]; warnings: Issue[]; kind: 'proof' | 'print' }) => foundText(found, kind),
  /**
   * The Book check that an export leaves: `renderDiagnostics` of src/check-report.ts, without the previews that are still loading,
   * and the rows of the app's panel (src/check-panel.ts). `book`: what was drawn.
   */
  exportCheck: (given: { errors: Issue[]; warnings: Issue[]; book: RenderProject }) => {
    const { errors, warnings, notes } = takeAway(given);
    return {
      diagnostics: [...errors.map((issue) => issueDiagnostic(issue, 'error')), ...emptyBoxes(warnings.map((issue) => issueDiagnostic(issue, 'warning'))), ...awayDiagnostics(notes)],
      panel: checkPanel(given.book, given),
    };
  },
};
/** Both ways as JSON text. */
(globalThis as unknown as { imageflowChecks: unknown }).imageflowChecks = (name: keyof typeof functions, given: string) =>
  JSON.stringify((functions[name] as (given: unknown) => unknown)(JSON.parse(given)));
