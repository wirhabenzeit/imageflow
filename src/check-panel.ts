import { awayText, mirrorCopies } from './away-originals';
import { failureText, loadingPreviews } from './check-report';
import { issueText } from './desktop';
import type { Issue, RenderStatus } from './desktop';
import { checkRows, issueKeys, namedMessage, occurrenceText, rowMessages } from './issue-groups';
import type { CheckRow } from './issue-groups';
import { coverInstance } from './project';
import type { PageSide, RenderProject } from './project';
import { sourceFileName, sourcePath } from './source-locations';
import type { SourceAway, SourceKind } from './source-locations';
import type { TemplateLocation } from './template-location';

/**
 * Book check's panel for the native app, whose page makes the report: the rows of `checkRows` with everything that is
 * said of each place worked out, as `BookCheck.tsx` does as it draws them. The app adds what only it knows: page
 * numbers and pictures.
 */
export type CheckPanelSource = { kind: 'photo' | 'text' | 'file'; id: string; name: string };
export type CheckPanelItem = {
  /** Which finding it is, across checks (`issueKeys`). */
  key: string;
  spread?: string; cover?: true; page?: PageSide; box?: string; element?: string;
  source?: CheckPanelSource;
  /** What tells this place from the others of its row. */
  text?: string;
  /** What Copy Message puts on the clipboard. */
  copy: string;
  /** The line of the template that threw, where it could be told. */
  path?: string; line?: number; column?: number;
};
export type CheckPanelRow = {
  key: string; level: CheckRow['level']; title: string; detail?: string; fix?: string;
  messages: string[];
  away?: SourceAway;
  /** The title of a row about originals that are elsewhere, when only one spread's (or the cover's) are listed. */
  scoped?: Record<string, string>;
  items: CheckPanelItem[];
};

type Book = Pick<RenderProject, 'project' | 'photos' | 'texts' | 'sources'>;
/**
 * The first heading of a text, which names it. It is handed in: reading Markdown takes parsers, which this module does
 * without. Where none is given a text is named after its file, as in the native app's own rows (mac/Sources/AgentTools/CheckRows.swift).
 */
export type TextHeading = (id: string, contents: string) => string | undefined;
/** A finding that may name the line of the template at fault: a type error, or a layout that threw. */
export type PanelIssue = Issue & Partial<TemplateLocation>;

const target = (issue: Issue) => issue.cover ? coverInstance : issue.spread;

function sourceOf(book: Book, { source, sourceKind }: Issue, textHeading?: TextHeading): (CheckPanelSource & { path?: string }) | undefined {
  if (!source) return undefined;
  const status = (kind: SourceKind) => book.sources?.[kind + ':' + source];
  const photo = Object.hasOwn(book.photos, source) ? book.photos[source] : undefined;
  if ((!sourceKind || sourceKind === 'photo') && (photo || status('photo'))) {
    const locator = (status('photo') as { locator?: { path?: string } } | undefined)?.locator;
    return { kind: 'photo', id: source, name: photo?.title || status('photo')?.name || source, path: locator?.path };
  }
  if ((!sourceKind || sourceKind === 'markdown') && Object.hasOwn(book.project.texts, source)) {
    const text = Object.hasOwn(book.texts, source) ? book.texts[source] : undefined;
    const heading = text === undefined ? undefined : textHeading?.(source, text);
    const path = sourcePath(book.project.texts[source]);
    return { kind: 'text', id: source, name: heading ?? sourceFileName(path), path };
  }
  if (Object.hasOwn(book.project.files, source)) {
    const path = sourcePath(book.project.files[source]);
    return { kind: 'file', id: source, name: sourceFileName(path), path };
  }
  return undefined;
}

function readable(book: Book, issue: Issue, textHeading?: TextHeading) {
  const found = sourceOf(book, issue, textHeading);
  return issue.source && found ? namedMessage(issue.message, { id: issue.source, path: found.path, name: found.name }) : issue.message;
}

export function checkPanel(book: Book, found: { errors: readonly PanelIssue[]; warnings: readonly Issue[] }, textHeading?: TextHeading): CheckPanelRow[] {
  const rows = checkRows(found);
  const keys = issueKeys(rows);
  const message = (issue: Issue) => readable(book, issue, textHeading);
  return rows.map((row) => {
    const items = row.items.map((issue): CheckPanelItem => {
      const source = sourceOf(book, issue, textHeading);
      const text = occurrenceText(row, issue, message);
      const { path, line, column } = issue as PanelIssue;
      return {
        key: keys.get(issue)!,
        ...(issue.spread ? { spread: issue.spread } : {}), ...(issue.cover ? { cover: true as const } : {}), ...(issue.page ? { page: issue.page } : {}),
        ...(issue.box ? { box: issue.box } : {}), ...(issue.element ? { element: issue.element } : {}),
        ...(source ? { source: { kind: source.kind, id: source.id, name: source.name } } : {}),
        ...(text ? { text } : {}), ...(path ? { path, line, column } : {}),
        copy: issueText(issue) + (path ? ' (' + [path, line].filter((part) => part !== undefined).join(':') + ')' : ''),
      };
    });
    const { note } = row;
    const scoped = note && Object.fromEntries([...new Set(row.items.flatMap((issue) => target(issue) ?? []))].map((spread) => {
      const own = row.items.filter((issue) => target(issue) === spread);
      return [spread, awayText({ away: note.away, sources: [...new Set(own.flatMap(({ source }) => source ?? []))],
        ...(note.away === 'mirror' ? { copies: mirrorCopies(own) } : {}) })];
    }));
    return {
      key: row.key, level: row.level, title: row.title, ...(row.detail ? { detail: row.detail } : {}), ...(row.fix ? { fix: row.fix } : {}),
      messages: rowMessages(row, message), ...(note ? { away: note.away, scoped } : {}), items,
    };
  });
}

/**
 * The panel of a whole render status, also of one that failed. `found`: what the app found by other means, such as the
 * template's type errors.
 */
export function statusPanel(book: Book, status: RenderStatus, locate: (stack: string | undefined) => TemplateLocation | undefined = () => undefined,
  found: readonly PanelIssue[] = [], textHeading?: TextHeading): CheckPanelRow[] {
  if (status.state === 'ready') return checkPanel(book, { errors: [...found, ...status.errors],
    warnings: [...status.warnings, ...loadingPreviews(book).map(({ message, code, suggestion }) => ({ message, code, suggestion }))] }, textHeading);
  const at = locate(status.stack);
  const failures: PanelIssue[] = status.layoutFailures
    ? status.layoutFailures.map(({ spread, page, message, stack }) => ({ message, code: 'layout-render-failed', spread, ...(page ? { page } : {}), ...locate(stack) }))
    : status.declarationIssues
      ? status.declarationIssues.map(({ path, message }) => ({ message: (path ? path + ': ' : '') + message, code: path === 'id' ? 'template-id-mismatch' : 'template-declaration-invalid' }))
      : [{ message: failureText(status, !!at), code: 'render-failed', ...at }];
  return checkPanel(book, { errors: [...found, ...failures], warnings: [] }, textHeading);
}
