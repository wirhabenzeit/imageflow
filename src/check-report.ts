import { assetUsage } from './asset-usage';
import type { AuthoringDiagnostic } from './authoring';
import { awayDiagnostics, takeAway, withoutReported } from './away-originals';
import type { Issue, LayoutFailure, RenderStatus } from './desktop';
import type { Project, RenderProject } from './project';
import type { SourceStatus } from './source-locations';

/**
 * What the Book check says of a book that was rendered, from the status its render reports. The Electron app asks from
 * its main process (desktop/check.ts); the page that rendered the book for the native app answers itself
 * (`window.imageflowCheckReport`). Pure module: no host APIs.
 */
type ReadyStatus = Extract<RenderStatus, { state: 'ready' }>;
type Rendered = { project: Project; sources?: Record<string, SourceStatus> };
/** Where a stack names a line of the template, as far as the host can tell. */
type Locate = (stack: string | undefined) => { path: string; line: number; column: number } | undefined;

export function issueDiagnostic(issue: Issue, severity: 'error' | 'warning'): AuthoringDiagnostic {
  const { message, code, spread, cover, where, box, element, page, source, parameter, details, suggestion } = issue;
  const location = Object.fromEntries(Object.entries({ spread, cover, box, element, page, source, parameter, where })
    .filter(([, value]) => value !== undefined && value !== ''));
  return {
    code: code ?? (severity === 'error' ? 'layout-error' : 'layout-warning'), stage: 'render', severity, message,
    ...(Object.keys(location).length ? { location } : {}),
    ...(details && Object.keys(details).length ? { details } : {}),
    ...(suggestion ? { suggestion } : {}),
  };
}

/**
 * Empty photo boxes as one finding with their places, where there are several: a new book has dozens, and each alone
 * repeated the same message and suggestion. The first stays where the others were.
 */
export function emptyBoxes(diagnostics: AuthoringDiagnostic[]): AuthoringDiagnostic[] {
  const empty = diagnostics.filter(({ code }) => code === 'photo-box-empty');
  if (empty.length < 2) return diagnostics;
  const occurrences = empty.map(({ location }) => Object.fromEntries(Object.entries(location ?? {})
    .filter(([key]) => ['spread', 'page', 'box', 'where'].includes(key))) as NonNullable<AuthoringDiagnostic['occurrences']>[number]);
  const merged: AuthoringDiagnostic = { code: 'photo-box-empty', stage: 'render', severity: 'warning',
    message: empty.length + ' photo boxes are empty, so they print nothing.', occurrences,
    suggestion: 'Place photos in them, or choose layouts without those boxes.' };
  const first = diagnostics.indexOf(empty[0]);
  return diagnostics.flatMap((item, index) => index === first ? [merged] : item.code === 'photo-box-empty' ? [] : [item]);
}

/** Placed photos drawn as empty frames because their previews are still being fetched: one finding for all of them. */
export function loadingPreviews({ project, sources = {} }: Rendered): AuthoringDiagnostic[] {
  // Which IDs are photos is all the usage asks of the index.
  const photoIndex = Object.fromEntries(Object.values(sources).flatMap(({ kind, id }) => kind === 'photo' ? [[id, {}]] : []));
  const photos = Object.keys(assetUsage({ project, photoIndex }, []).photo).filter((id) => sources['photo:' + id]?.pending);
  if (!photos.length) return [];
  return [{ code: 'photo-preview-loading', stage: 'render', severity: 'warning',
    message: photos.length === 1 ? 'The preview of a placed photo is still loading. It is drawn as an empty frame of its size.'
      : 'The previews of ' + photos.length + ' placed photos are still loading. They are drawn as empty frames of their size.',
    details: { photos: photos.length }, suggestion: 'The layout is checked, the resolution of these photos is not. Check again once ImageFlow has loaded them.' }];
}

/** The findings of a book that rendered. */
export function renderDiagnostics(status: ReadyStatus, book: Rendered): AuthoringDiagnostic[] {
  const found = takeAway(status);
  return [
    // Originals that are elsewhere are one finding with its places, not one per photo and box (#308); the status keeps each.
    ...found.errors.map((issue) => issueDiagnostic(issue, 'error')),
    ...emptyBoxes(found.warnings.map((issue) => issueDiagnostic(issue, 'warning'))),
    ...awayDiagnostics(found.notes),
    ...loadingPreviews(book),
  ];
}

/** Each layout that failed is named with its spread and, where the host can tell, the template line that threw. */
export function layoutFailureDiagnostics(failures: readonly LayoutFailure[], locate: Locate = () => undefined): AuthoringDiagnostic[] {
  return failures.map(({ spread, page, message, stack }) => {
    const at = locate(stack);
    return { code: 'layout-render-failed', stage: 'render' as const, severity: 'error' as const, message,
      location: { spread, ...(page ? { page } : {}), ...at },
      suggestion: 'Fix the layout code' + (at ? ' at ' + at.path + ':' + at.line : '') + ' so it renders one <Spread> for this content; ' +
        'guard empty, long or malformed inputs, or change the spread\'s parameters or layout.' };
  });
}

export function declarationDiagnostics(issues: readonly { path: string; message: string }[]): AuthoringDiagnostic[] {
  return issues.map(({ path, message }) => ({
    code: path === 'id' ? 'template-id-mismatch' : 'template-declaration-invalid', stage: 'template' as const, severity: 'error' as const,
    message: (path ? path + ': ' : '') + message, location: { path: 'template/index.tsx', ...(path ? { declaration: path } : {}) },
    suggestion: path === 'id' ? 'Use the template ID that project.json names, or, for a fork with an ID of its own, name that template as basedOn: { id, version }.'
      : 'Change the declaration at ' + (path || 'the template root') + ' in the default export of template/index.tsx so it satisfies the template API.',
  }));
}

/** What the page that drew the exterior cover alone (`view=cover-check`) found. */
export type CoverStatus = Pick<ReadyStatus, 'state' | 'errors' | 'warnings'> | { state: 'error'; message: string };
/** The findings of the content and of its cover, as `check_book` joins them for both. A cover that could not be drawn is an error on it. */
export function withCover(status: RenderStatus, cover: CoverStatus): RenderStatus {
  if (status.state !== 'ready') return status;
  const found = cover.state === 'ready' ? cover : { errors: [{ message: cover.message, code: 'render-failed', cover: true as const, where: 'Cover' }], warnings: [] };
  return { ...status, errors: [...status.errors, ...found.errors], warnings: withoutReported([...status.warnings, ...found.warnings], found.errors) };
}

/**
 * A failure of the whole render, which no spread is named for. Where no line of the template is in its stack, the fault is
 * ImageFlow's own, and the place in its code is all there is to report.
 */
export function failureText(status: { message: string; stack?: string }, inTemplate: boolean) {
  const frame = inTemplate ? undefined : /\/assets\/([\w.-]+\.js:\d+:\d+)/.exec(status.stack ?? '')?.[1];
  return status.message + (frame ? ' (in ImageFlow itself, at ' + frame + ')' : '');
}

export type CheckReport = { state: 'ready' | 'error'; diagnostics: AuthoringDiagnostic[]; pages?: number };
/** The whole report of a render, also of one that failed. */
export function checkReport(status: RenderStatus, book: Pick<RenderProject, 'project' | 'sources'>, locate?: Locate): CheckReport {
  if (status.state === 'ready') return { state: 'ready', diagnostics: renderDiagnostics(status, book), pages: status.pages };
  if (status.layoutFailures) return { state: 'error', diagnostics: layoutFailureDiagnostics(status.layoutFailures, locate) };
  if (status.declarationIssues) return { state: 'error', diagnostics: declarationDiagnostics(status.declarationIssues) };
  const at = locate?.(status.stack);
  return { state: 'error', diagnostics: [{ code: 'render-failed', stage: 'render', severity: 'error', message: failureText(status, !!at), ...(at ? { location: at } : {}) }] };
}
