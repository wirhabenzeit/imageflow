// The explicit lifecycle of the React editor when it runs inside the native Mac shell's embedded browser.
// The bridge transports these operations over HTTP; React owns the transient editing state and the save queue.
//
// Opening a spread uses its stable ID (never a positional index or a synthetic thumbnail click). Finishing first
// flushes whichever editor is open (crop, inline text, parameter popover or template element editor), then waits for
// the real edit queue to drain, reports any failed saves and returns the committed document revision. Reload forces
// the mounted spread to render a given revision (a fresh live frame, without bouncing through another spread), and
// dispose tears down waits and rejects later lifecycle calls.

export const COVER_SPREAD_ID = '.cover';
export const EMBEDDED_EDITOR_GLOBAL = '__imageflowEmbedded';
export const EMBEDDED_EDITOR_READY_EVENT = 'imageflow-embedded-ready';

export type EmbeddedGeometry = {
  spreadId: string;
  x: number;
  y: number;
  width: number;
  height: number;
  viewport: { width: number; height: number };
};

export type EmbeddedSpreadInfo = {
  spreadId: string;
  sheet: number | null;
  revision: string | null;
  geometry: EmbeddedGeometry | null;
};

export type CommittedRevision = {
  revision: string;
  spreadId: string | null;
  sheet: number | null;
};

export type EmbeddedErrorCode = 'invalid' | 'save-failed' | 'reload-failed' | 'disposed' | 'timeout' | 'gone';

export class EmbeddedEditorError extends Error {
  readonly code: EmbeddedErrorCode;
  /** The last committed revision, when known, so a host can keep its document state in step after a failed save. */
  readonly revision: string | undefined;

  constructor(message: string, code: EmbeddedErrorCode = 'save-failed', revision?: string) {
    super(message);
    this.name = 'EmbeddedEditorError';
    this.code = code;
    this.revision = revision;
  }
}

export interface EmbeddedSpreadOptions {
  /** When supplied, the editor first syncs its document state to this revision before selecting the spread. */
  revision?: string;
  /** The page of the spread to select, on one of two pages. */
  page?: 'left' | 'right';
}

/** An editor the host opens by name, with no click on the page: a document editor, or an element's on the open sheet. */
export type EmbeddedEditorRequest = ({ editor: string } | { element: string }) & { page?: 'left' | 'right' };

export interface EmbeddedEditor {
  openSpread(id: string, options?: EmbeddedSpreadOptions): Promise<EmbeddedSpreadInfo>;
  finishEditing(): Promise<CommittedRevision>;
  reload(revision: string): Promise<EmbeddedSpreadInfo>;
  /** False where there is nothing to open: no such editor, or a sheet with no layout. */
  openEditor(request: EmbeddedEditorRequest): Promise<boolean>;
  /** Selects a page of the sheet that is open; false where another one is. */
  selectPage(spread: string, page: 'left' | 'right'): boolean;
  /** Keeps the box of a Book check finding outlined while the host's panel looks at it. */
  showFinding(finding: { spread: string; box: string; page?: 'left' | 'right' } | undefined): boolean;
  dispose(): Promise<void>;
}

export type EmbeddedEditorGlobal = {
  editor?: EmbeddedEditor;
  [key: string]: unknown;
};

export type EmbeddedFinishRef = { current: (() => Promise<void>) | null };

/** The book's sheets in display order: the exterior cover, when the book has one, then its spreads. */
export function embeddedSheetIds(project: { cover?: unknown; spreads?: readonly { id: string }[] }, coverOffered = true): string[] {
  return [...(project.cover && coverOffered ? [COVER_SPREAD_ID] : []), ...(project.spreads ?? []).map((spread) => spread.id)];
}

/** A spread's zero-based sheet index in the open book, or undefined when the spread is not in the book. */
export function embeddedSheetIndex(project: { cover?: unknown; spreads?: readonly { id: string }[] }, spreadId: string, coverOffered = true): number | undefined {
  const index = embeddedSheetIds(project, coverOffered).indexOf(spreadId);
  return index < 0 ? undefined : index;
}

const messageOf = (error: unknown) => error instanceof Error ? error.message : String(error);

/**
 * Flushes active editors and drains the actual save queue, collecting every failure. All registered editors get a
 * chance to flush and the queue is always drained before failing, so a finished or failed lifecycle never leaves a
 * delayed save running behind it.
 */
export async function finishEmbeddedEdits(options: {
  flush: readonly (() => Promise<void>)[];
  drain: () => Promise<void>;
  takeFailures: () => readonly string[];
  committed: () => CommittedRevision;
}): Promise<CommittedRevision> {
  const flushErrors: string[] = [];
  const queueErrors: string[] = [];
  const add = (list: string[], message: string) => {
    const text = message.trim();
    if (text && !list.includes(text)) list.push(text);
  };
  for (const flush of options.flush) {
    try {
      await flush();
    } catch (error) {
      add(flushErrors, messageOf(error));
    }
  }
  try {
    await options.drain();
  } catch (error) {
    add(flushErrors, messageOf(error));
  }
  for (const failure of options.takeFailures()) add(queueErrors, failure);
  let committed: CommittedRevision | undefined;
  try {
    committed = options.committed();
  } catch (error) {
    add(flushErrors, messageOf(error));
  }
  // The queue's own error is the most accurate reason a save was rejected (for example a disk error the editor
  // component only surfaces as "could not be saved"); fall back to an editor's message when the queue has none.
  const errors = queueErrors.length ? queueErrors : flushErrors;
  if (errors.length) throw new EmbeddedEditorError(errors.join('; '), 'save-failed', committed?.revision);
  if (!committed) throw new EmbeddedEditorError('The editor has no open book.', 'invalid');
  return committed;
}
