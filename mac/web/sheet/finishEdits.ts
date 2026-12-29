// Finishing what is being edited: the editor that is open saves and closes, and every edit of the page is answered.
const messageOf = (error: unknown) => error instanceof Error ? error.message : String(error);

/**
 * Flushes the open editors and drains the queue of edits, collecting every failure. All editors get a
 * chance to flush and the queue is always drained before failing, so a finished or failed lifecycle never leaves a
 * delayed save running behind it.
 */
export async function finishEdits<T>(options: {
  flush: readonly (() => Promise<void>)[];
  drain: () => Promise<void>;
  takeFailures: () => readonly string[];
  /** What the page shows once all is saved. */
  committed: () => T;
}): Promise<T> {
  const flushErrors = new Set<string>();
  for (const step of [...options.flush, options.drain]) {
    try { await step(); } catch (error) { flushErrors.add(messageOf(error)); }
  }
  const queueErrors = new Set(options.takeFailures());
  // The queue's own error is the most accurate reason a save was rejected (for example a disk error the editor
  // component only surfaces as "could not be saved"); fall back to an editor's message when the queue has none.
  const errors = queueErrors.size ? queueErrors : flushErrors;
  if (errors.size) throw new Error([...errors].join('; '));
  return options.committed();
}
